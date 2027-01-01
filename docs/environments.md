# Developer environments and model files

Open **Developer Cleanup → Environments** and pick a category. Choose **Check** or press **⌘R**. Switch categories to compare results without rescanning. Leaving the manager releases its inventory. Canceling a refresh preserves the last completed result.

Select a row for its full path, Finder reveal and instructions for its original manager. When a check command is shown, **Copy command** puts a fixed command on the clipboard. The app never runs it. Review the command in your terminal before using it. Some providers start their own service when you call their CLI.

## Runtimes and SDKs

| Category | Default locations checked |
| --- | --- |
| Rust | `~/.rustup/toolchains` |
| Python | `~/.pyenv/versions`, `~/.virtualenvs`, `~/.conda/envs`, `~/miniconda3/envs`, `~/anaconda3/envs` |
| Node.js | `~/.nvm/versions/node`, `~/.volta/tools/image/node`, `~/.local/share/fnm/node-versions` |
| Apple | Platform SDKs inside `/Applications/Xcode.app`, command line tools SDKs, and user devices under `~/Library/Developer/CoreSimulator/Devices` |
| Android | `~/Library/Android/sdk/platforms`, `~/Library/Android/sdk/system-images`, `~/.android/avd` |

The Rust scanner measures these locations sequentially. Search versions and paths with **⌘F**. **Over 180 days** filters by installation folder modification time. Recent use often leaves this date unchanged. A project can also pin a different toolchain through a [Rust override](https://rust-lang.github.io/rustup/overrides.html) or another project setting.

Check dependencies and preserve device data before changing installations. Use the original package manager or IDE for removal. Project-specific Python environments with a `pyvenv.cfg` marker also appear in **Developer Cleanup → Projects**.

## Comparing local models

**Model files** compares local payloads across providers without connecting to a model server or loading an embedding model.

- [Ollama](https://docs.ollama.com/faq) uses `~/.ollama/models`. The inventory reads local registry manifests, groups tags that reference the same model layer, and lists that layer once. Manage tags with Ollama. Deleting an individual blob could break several models.
- [Hugging Face](https://huggingface.co/docs/huggingface_hub/en/guides/manage-cache) checks 64-character hexadecimal blob names in `~/.cache/huggingface/hub/models--*/blobs`. A single repository may include several revisions or shards.
- [LM Studio](https://lmstudio.ai/docs/cli) checks GGUF and safetensors files under the publisher and model folders in `~/.lmstudio/models` and `~/.cache/lm-studio/models`.

The manager skips repeated hard links. It groups files by size and reads up to three 4 KiB samples from same-sized candidates. A shared group number indicates possible copies. **Verify matches** reads the candidate groups in full, one file at a time in 256 KiB chunks, and keeps only matches with the same SHA-256 digest. This operation can take time for large files. Canceling preserves the sampled results.

Even verified copies may be needed by separate apps. File sizes are logical bytes, and shared storage can reduce reclaimable space. The manager never selects files for removal. **Review AI models** opens the existing review workflow for Hugging Face repositories and supported LM Studio GGUF files. Check the scope carefully because a repository includes more than its matching blob.

## Limits and verification

Only supported default paths are checked. Custom locations, linked directories and unavailable files may be absent. The inventory displays up to 1,024 entries per category. Model discovery also bounds directory entries and layer references at 16,384 each and limits decoded metadata files to 256 KiB. A skipped count or limit indicator means the inventory may be incomplete.

Run `make native-test` for generated fixtures covering runtime discovery, SDKs, simulator names, shared layers, hard links, malformed manifests, ambiguous samples, changed files and cancellation.
