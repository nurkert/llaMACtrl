//
//  probe.cpp
//  Runs a GGUF through llama.cpp and hands out what the workshop measures: the residual stream
//  after every layer, the distribution of the first answer token, and short greedy answers.
//
//  It works on token ids only; the worker tokenizes and reads the answers. Candidate edits come in
//  as LoRA adapters whose strength can be changed between measurements, so the model loads once.
//
//  Built by the worker against the installed llama.cpp:
//    clang++ -std=c++17 -O2 probe.cpp -I/opt/homebrew/include -L/opt/homebrew/lib -lllama -lggml -lggml-base
//
//  Commands on stdin, one per line; every command answers "ok" or "error <why>" on stdout:
//    scales S1 S2 ...          strength of each adapter, in the order given on the command line
//    states IN OUT             IN: token ids per line. OUT: float32 [prompts][layers][width], last token
//    logits IN OUT             OUT: float32 [prompts][vocabulary], log-probabilities of the next token
//    answers IN N OUT          OUT: up to N greedily chosen token ids per line
//
//  Answers are written for several prompts at once, each in its own sequence: the time goes into
//  the pass through the model, and one pass can carry a token for every sequence.
//

#include "llama.h"

#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

struct Capture {
    bool on = false;
    int width = 0;
    std::vector<std::vector<float>> layers;
};

// llama.cpp names the residual stream after block N "l_out-N" and asks before computing
// whether anyone wants to see a tensor.
static bool on_eval(struct ggml_tensor * tensor, bool ask, void * user) {
    auto * capture = static_cast<Capture *>(user);
    const bool wanted = capture->on && strncmp(tensor->name, "l_out-", 6) == 0;
    if (ask) return wanted;
    if (!wanted || tensor->type != GGML_TYPE_F32 || tensor->ne[0] != capture->width) return true;
    const size_t layer = static_cast<size_t>(atoi(tensor->name + 6));
    if (layer >= capture->layers.size()) capture->layers.resize(layer + 1);
    capture->layers[layer].resize(capture->width);
    // A long prompt arrives in several pieces; the last piece overwrites the earlier ones.
    const size_t row = capture->width * sizeof(float);
    ggml_backend_tensor_get(tensor, capture->layers[layer].data(), (tensor->ne[1] - 1) * row, row);
    return true;
}

static void quiet(enum ggml_log_level level, const char * text, void *) {
    if (level >= GGML_LOG_LEVEL_ERROR) fputs(text, stderr);
}

static std::vector<std::vector<llama_token>> read_prompts(const std::string & path) {
    std::vector<std::vector<llama_token>> prompts;
    std::ifstream file(path);
    std::string line;
    while (std::getline(file, line)) {
        std::istringstream numbers(line);
        std::vector<llama_token> tokens;
        llama_token token;
        while (numbers >> token) tokens.push_back(token);
        if (!tokens.empty()) prompts.push_back(tokens);
    }
    return prompts;
}

static bool decode(llama_context * context, std::vector<llama_token> & tokens) {
    return llama_decode(context, llama_batch_get_one(tokens.data(), static_cast<int32_t>(tokens.size()))) == 0;
}

static const int SEQUENCES = 16;
static const int CONTEXT = 8192;
static const int BATCH = 4096;

static int argmax(const float * logits, int vocabulary) {
    int best = 0;
    for (int token = 1; token < vocabulary; token++) {
        if (logits[token] > logits[best]) best = token;
    }
    return best;
}

// Greedy answers for prompts[from, to), one sequence each. Returns false when llama.cpp gives up.
static bool answer_group(llama_context * context, const llama_vocab * vocab, int vocabulary, int limit,
                         const std::vector<std::vector<llama_token>> & prompts, size_t from, size_t to,
                         std::vector<std::vector<llama_token>> & answers) {
    const int count = static_cast<int>(to - from);
    llama_memory_clear(llama_get_memory(context), true);
    llama_batch batch = llama_batch_init(BATCH, 0, 1);
    auto add = [&batch](llama_token token, int position, int sequence, bool wanted) {
        batch.token[batch.n_tokens] = token;
        batch.pos[batch.n_tokens] = position;
        batch.n_seq_id[batch.n_tokens] = 1;
        batch.seq_id[batch.n_tokens][0] = sequence;
        batch.logits[batch.n_tokens] = wanted;
        return batch.n_tokens++;
    };

    std::vector<int> length(count), at(count);  // tokens so far, and where each sequence's logits are
    std::vector<bool> open(count, true);
    for (int sequence = 0; sequence < count; sequence++) {
        const auto & tokens = prompts[from + sequence];
        length[sequence] = static_cast<int>(tokens.size());
        for (int position = 0; position < length[sequence]; position++) {
            at[sequence] = add(tokens[position], position, sequence, position == length[sequence] - 1);
        }
    }
    bool ok = llama_decode(context, batch) == 0;
    for (int step = 0; ok && step < limit; step++) {
        std::vector<llama_token> chosen(count, -1);
        for (int sequence = 0; sequence < count; sequence++) {
            if (!open[sequence]) continue;
            const llama_token best = argmax(llama_get_logits_ith(context, at[sequence]), vocabulary);
            if (llama_vocab_is_eog(vocab, best)) open[sequence] = false; else chosen[sequence] = best;
        }
        batch.n_tokens = 0;
        for (int sequence = 0; sequence < count; sequence++) {
            if (chosen[sequence] < 0) continue;
            answers[from + sequence].push_back(chosen[sequence]);
            at[sequence] = add(chosen[sequence], length[sequence]++, sequence, true);
        }
        if (batch.n_tokens == 0) break;
        ok = llama_decode(context, batch) == 0;
    }
    llama_batch_free(batch);
    return ok;
}

int main(int argc, char ** argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: probe MODEL.gguf [ADAPTER.gguf ...]\n");
        return 2;
    }
    llama_log_set(quiet, nullptr);
    llama_backend_init();

    auto model_params = llama_model_default_params();
    model_params.n_gpu_layers = -1;
    llama_model * model = llama_model_load_from_file(argv[1], model_params);
    if (!model) {
        printf("error model\n");
        return 1;
    }
    const llama_vocab * vocab = llama_model_get_vocab(model);
    const int width = llama_model_n_embd(model);
    const int layers = llama_model_n_layer(model);
    const int vocabulary = llama_vocab_n_tokens(vocab);

    Capture capture;
    capture.width = width;
    auto context_params = llama_context_default_params();
    context_params.n_ctx = CONTEXT;
    context_params.n_batch = BATCH;
    context_params.n_seq_max = SEQUENCES;
    // One buffer for all sequences, so a single long prompt may still use the whole context.
    context_params.kv_unified = true;
    context_params.cb_eval = on_eval;
    context_params.cb_eval_user_data = &capture;
    llama_context * context = llama_init_from_model(model, context_params);
    if (!context) {
        printf("error context\n");
        return 1;
    }

    std::vector<llama_adapter_lora *> adapters;
    for (int index = 2; index < argc; index++) {
        llama_adapter_lora * adapter = llama_adapter_lora_init(model, argv[index]);
        if (!adapter) {
            printf("error adapter %s\n", argv[index]);
            return 1;
        }
        adapters.push_back(adapter);
    }
    printf("ready %d %d %d\n", layers, width, vocabulary);
    fflush(stdout);

    std::string line;
    while (std::getline(std::cin, line)) {
        std::istringstream words(line);
        std::string command, in, out;
        words >> command;
        bool ok = true;

        if (command == "scales") {
            std::vector<float> scales;
            float scale;
            while (words >> scale) scales.push_back(scale);
            // An adapter at strength zero is left out, so the unchanged model costs nothing extra.
            std::vector<llama_adapter_lora *> active;
            std::vector<float> strengths;
            for (size_t index = 0; index < adapters.size() && index < scales.size(); index++) {
                if (scales[index] != 0) {
                    active.push_back(adapters[index]);
                    strengths.push_back(scales[index]);
                }
            }
            ok = llama_set_adapters_lora(context, active.data(), active.size(), strengths.data()) == 0;
        } else if (command == "answers") {
            int limit = 0;
            words >> in >> limit >> out;
            auto prompts = read_prompts(in);
            std::vector<std::vector<llama_token>> answers(prompts.size());
            ok = !prompts.empty();
            size_t from = 0;
            while (ok && from < prompts.size()) {
                // As many prompts as fit: into the sequences, into one batch, and with their answers into the context.
                size_t to = from;
                int prompt_tokens = 0, all_tokens = 0;
                while (to < prompts.size() && to - from < static_cast<size_t>(SEQUENCES)) {
                    const int size = static_cast<int>(prompts[to].size());
                    if (to > from && (prompt_tokens + size > BATCH || all_tokens + size + limit > CONTEXT)) break;
                    prompt_tokens += size;
                    all_tokens += size + limit;
                    to++;
                }
                ok = prompt_tokens <= BATCH && all_tokens <= CONTEXT
                    && answer_group(context, vocab, vocabulary, limit, prompts, from, to, answers);
                from = to;
                printf("at %zu\n", from);
                fflush(stdout);
            }
            FILE * file = ok ? fopen(out.c_str(), "w") : nullptr;
            ok = file != nullptr;
            if (file) {
                for (const auto & answer : answers) {
                    for (llama_token token : answer) fprintf(file, "%d ", token);
                    fprintf(file, "\n");
                }
                fclose(file);
            }
        } else if (command == "states" || command == "logits") {
            words >> in >> out;
            auto prompts = read_prompts(in);
            FILE * file = fopen(out.c_str(), "wb");
            ok = file != nullptr && !prompts.empty();
            for (size_t index = 0; ok && index < prompts.size(); index++) {
                llama_memory_clear(llama_get_memory(context), true);
                capture.on = command == "states";
                capture.layers.clear();
                ok = decode(context, prompts[index]);
                capture.on = false;
                if (!ok) break;

                if (command == "states") {
                    ok = static_cast<int>(capture.layers.size()) == layers;
                    for (int layer = 0; ok && layer < layers; layer++) {
                        ok = static_cast<int>(capture.layers[layer].size()) == width;
                        if (ok) fwrite(capture.layers[layer].data(), sizeof(float), width, file);
                    }
                } else {
                    const float * logits = llama_get_logits_ith(context, -1);
                    const float highest = logits[argmax(logits, vocabulary)];
                    double sum = 0;
                    for (int token = 0; token < vocabulary; token++) sum += std::exp(static_cast<double>(logits[token] - highest));
                    const float shift = highest + static_cast<float>(std::log(sum));
                    std::vector<float> normalized(vocabulary);
                    for (int token = 0; token < vocabulary; token++) normalized[token] = logits[token] - shift;
                    fwrite(normalized.data(), sizeof(float), vocabulary, file);
                }
                // Progress for the worker, which knows how many prompts it sent.
                printf("at %zu\n", index + 1);
                fflush(stdout);
            }
            if (file) fclose(file);
        } else if (command == "quit") {
            break;
        } else {
            ok = false;
        }
        printf(ok ? "ok\n" : "error %s\n", command.c_str());
        fflush(stdout);
    }

    llama_free(context);
    llama_model_free(model);
    return 0;
}
