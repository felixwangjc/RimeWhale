// Copy the GPT-2 language model unchanged. llama.cpp does not load Nova's
// optional entity and segmentation classifier tensors.
#include "ggml.h"
#include "gguf.h"
#include <cstring>
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    ggml_context *weights = nullptr;
    gguf_context *source = gguf_init_from_file(argv[1], {false, &weights});
    if (!source) return 1;
    gguf_context *out = gguf_init_empty();
    gguf_set_kv(out, source);
    for (int i = 0; i < gguf_get_n_tensors(source); ++i) {
        const char *name = gguf_get_tensor_name(source, i);
        if (strncmp(name, "ent.", 4) && strncmp(name, "seg.", 4))
            gguf_add_tensor(out, ggml_get_tensor(weights, name));
    }
    bool ok = gguf_write_to_file(out, argv[2], false);
    gguf_free(out); gguf_free(source); ggml_free(weights);
    return ok ? 0 : 1;
}
