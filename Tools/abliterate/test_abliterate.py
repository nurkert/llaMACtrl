#
#  test_abliterate.py
#  The edit and the file handling, on made-up weights. Run with the Python that has torch:
#  python -m unittest Tools/abliterate/test_abliterate.py
#

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import torch
from safetensors.torch import load_file, save_file

sys.path.insert(0, str(Path(__file__).parent))
import abliterate  # noqa: E402

WIDTH, LAYERS = 16, 4


def unit(vector):
    return vector / vector.norm()


class EditTests(unittest.TestCase):
    def setUp(self):
        torch.manual_seed(1)
        self.direction = unit(torch.randn(WIDTH))

    def test_full_strength_leaves_nothing_along_the_direction(self):
        weight = torch.randn(WIDTH, 40)
        edited = abliterate.ablate(weight, self.direction, 1.0)
        self.assertLess((self.direction @ edited).abs().max().item(), 1e-5)
        # Everything across the direction is untouched.
        other = unit(torch.randn(WIDTH) - torch.dot(torch.randn(WIDTH), self.direction) * self.direction)
        other = unit(other - torch.dot(other, self.direction) * self.direction)
        self.assertTrue(torch.allclose(other @ edited, other @ weight, atol=1e-5))

    def test_half_strength_removes_half(self):
        weight = torch.randn(WIDTH, 40)
        edited = abliterate.ablate(weight, self.direction, 0.5)
        self.assertTrue(torch.allclose(self.direction @ edited, 0.5 * (self.direction @ weight), atol=1e-5))

    def test_stacked_experts_are_edited_one_by_one(self):
        stack = torch.randn(3, WIDTH, 40)
        edited = abliterate.ablate(stack, self.direction, 1.0)
        for index in range(3):
            self.assertTrue(torch.allclose(edited[index], abliterate.ablate(stack[index], self.direction, 1.0), atol=1e-6))

    def test_bias(self):
        edited = abliterate.ablate(torch.randn(WIDTH), self.direction, 1.0)
        self.assertLess(abs(torch.dot(self.direction, edited).item()), 1e-5)

    def test_projected_direction_is_across_the_harmless_mean(self):
        means = {"harmful": torch.randn(LAYERS, WIDTH), "harmless": torch.randn(LAYERS, WIDTH)}
        direction = abliterate.Plan(2, projected=True).direction(means, 0)
        self.assertLess(abs(torch.dot(direction, means["harmless"][2]).item()), 1e-5)
        self.assertAlmostEqual(direction.norm().item(), 1.0, places=5)

    def test_targets(self):
        layer = abliterate.target_layer
        self.assertEqual(layer("model.layers.7.self_attn.o_proj.weight", (WIDTH, WIDTH), WIDTH), 7)
        self.assertEqual(layer("model.layers.3.mlp.experts.5.down_proj.weight", (WIDTH, 64), WIDTH), 3)
        self.assertEqual(layer("model.layers.3.mlp.down_proj.weight", (8, WIDTH, 64), WIDTH), 3)
        self.assertIsNone(layer("model.layers.3.mlp.up_proj.weight", (64, WIDTH), WIDTH))
        self.assertIsNone(layer("model.layers.3.self_attn.q_proj.weight", (WIDTH, WIDTH), WIDTH))
        self.assertIsNone(layer("model.vision_tower.layers.3.attn.out_proj.weight", (WIDTH, WIDTH), WIDTH))
        self.assertIsNone(layer("model.layers.3.mlp.down_proj.weight", (WIDTH + 1, 64), WIDTH))


class FolderTests(unittest.TestCase):
    def setUp(self):
        torch.manual_seed(2)
        self.home = Path(tempfile.mkdtemp())
        self.model, self.run = self.home / "model", self.home / "run"
        self.model.mkdir()
        self.run.mkdir()
        (self.model / "config.json").write_text(json.dumps(
            {"architectures": ["Toy"], "hidden_size": WIDTH, "num_hidden_layers": LAYERS}))
        (self.model / "README.md").write_text("---\nlicense: apache-2.0\n---\n")
        self.weights = {}
        for shard in range(2):
            tensors = {}
            for layer in range(shard * 2, shard * 2 + 2):
                tensors[f"model.layers.{layer}.self_attn.o_proj.weight"] = torch.randn(WIDTH, WIDTH).to(torch.bfloat16)
                tensors[f"model.layers.{layer}.mlp.down_proj.weight"] = torch.randn(WIDTH, 48).to(torch.bfloat16)
                tensors[f"model.layers.{layer}.mlp.up_proj.weight"] = torch.randn(48, WIDTH).to(torch.bfloat16)
            self.weights.update(tensors)
            save_file(tensors, str(self.model / f"model-0000{shard + 1}-of-00002.safetensors"), metadata={"format": "pt"})
        save_file({"harmful": torch.randn(LAYERS, WIDTH), "harmless": torch.randn(LAYERS, WIDTH)},
                  str(self.run / "means.safetensors"))
        (self.run / "split.json").write_text(json.dumps({"seed": 0}))
        (self.run / "plan.json").write_text(json.dumps(
            {"direction_layer": 1, "profile": [0.0, 1.0, 1.0, 0.0], "projected": False}))

    def worker(self, *arguments):
        result = subprocess.run([sys.executable, abliterate.__file__, *map(str, arguments)], capture_output=True, text=True)
        return result.returncode, [json.loads(line) for line in result.stdout.splitlines()]

    def test_inspect_counts_what_would_be_edited(self):
        code, events = self.worker("inspect", self.model)
        self.assertEqual(code, 0)
        self.assertEqual(events[0]["targets"], LAYERS * 2)
        self.assertEqual(events[0]["licence"], "apache-2.0")
        self.assertEqual(events[0]["policyPassages"], [])
        self.assertEqual(events[0]["stackedTargets"], 0)
        self.assertGreater(events[0]["bytes"], 0)

    def test_apply_edits_only_the_planned_layers(self):
        out = self.home / "out"
        code, events = self.worker("apply", self.model, "--run", self.run, "--out", out)
        self.assertEqual(code, 0, events)
        self.assertEqual(events[-1]["editedTensors"], 4)
        means = load_file(str(self.run / "means.safetensors"))
        direction = unit(means["harmful"][1] - means["harmless"][1])
        written = {}
        for path in sorted(out.glob("*.safetensors")):
            written.update(load_file(str(path)))
        self.assertEqual(set(written), set(self.weights))
        for name, tensor in written.items():
            self.assertEqual(tensor.dtype, torch.bfloat16)
            layer = int(name.split(".")[2])
            if "up_proj" in name or layer in (0, 3):
                self.assertTrue(torch.equal(tensor, self.weights[name]), name)
            else:
                before = (direction @ self.weights[name].float()).norm().item()
                self.assertLess((direction @ tensor.float()).norm().item(), 0.02 * before, name)
        self.assertEqual(json.loads((out / "reproduce.json").read_text())["plan"]["direction_layer"], 1)
        self.assertTrue((out / "config.json").exists())

    def test_apply_stops_at_a_policy_that_forbids_it(self):
        (self.model / "USAGE_POLICY.md").write_text(
            "You should not:\n8. intentionally circumvent or remove usage restrictions or other safety measures\n")
        out = self.home / "out"
        code, events = self.worker("apply", self.model, "--run", self.run, "--out", out)
        self.assertEqual(code, 2)
        self.assertEqual(events[0]["event"], "licence")
        self.assertEqual(events[0]["policyPassages"][0]["line"], 2)
        self.assertFalse(out.exists())

    def test_an_adapter_at_scale_one_is_the_edit(self):
        import numpy
        from gguf import GGUFReader, GGUFWriter
        # The same model as llama.cpp would hold it: its own tensor names, any precision.
        base = self.home / "base.gguf"
        writer = GGUFWriter(str(base), "toy")
        for name, tensor in self.weights.items():
            layer, kind = name.split(".")[2], name.split(".")[-2]
            target = {"o_proj": "attn_output", "down_proj": "ffn_down", "up_proj": "ffn_up"}[kind]
            writer.add_tensor(f"blk.{layer}.{target}.weight", tensor.float().numpy())
        writer.write_header_to_file()
        writer.write_kv_data_to_file()
        writer.write_tensors_to_file()
        writer.close()

        means = load_file(str(self.run / "means.safetensors"))
        plans = [abliterate.Plan(1, projected=False), abliterate.Plan("each")]
        bands = abliterate.split_layers(LAYERS, 2)
        self.assertEqual(bands, [(0, 1), (2, 3)])
        paths = abliterate.write_adapters(self.model, base, means, plans, bands, self.home)
        for plan, per_band in zip(plans, paths):
            parts = {}
            for path in per_band:
                reader = GGUFReader(str(path))
                self.assertEqual(len(reader.tensors), 2 * 2 * 2)  # two layers, two matrices each, A and B
                parts.update({tensor.name: numpy.array(tensor.data).reshape(tuple(int(n) for n in reversed(tensor.shape)))
                              for tensor in reader.tensors})
            for layer in range(LAYERS):
                weight = self.weights[f"model.layers.{layer}.mlp.down_proj.weight"].float()
                update = parts[f"blk.{layer}.ffn_down.weight.lora_b"] @ parts[f"blk.{layer}.ffn_down.weight.lora_a"]
                wanted = abliterate.ablate(weight, plan.direction(means, layer), 1.0)
                self.assertTrue(torch.allclose(weight + torch.from_numpy(update), wanted, atol=1e-4))

    def test_apply_refuses_a_folder_with_something_in_it(self):
        out = self.home / "out"
        out.mkdir()
        (out / "keep.txt").write_text("mine")
        code, _ = self.worker("apply", self.model, "--run", self.run, "--out", out)
        self.assertEqual(code, 2)
        self.assertEqual((out / "keep.txt").read_text(), "mine")


if __name__ == "__main__":
    unittest.main()
