# Similar Photos

Choose **Duplicates → Similar Photos**, select a folder of exported images and click **Scan Photos**. The scan starts in Pictures by default. It works on local files without a Photos account or a network service.

- Pick a group and click a thumbnail to see a larger preview, the path and the file size. Use the magnifying glass to reveal the file in Finder.
- Select only the versions you intend to remove. Each group must retain at least one picture of your choice. The app never preselects a keeper or a removal.
- **Review Selection** shows selected paths from every group. Local cleanup exclusions apply. Check for unique details, metadata and edits. A synced folder may propagate removals to other devices.
- **Move to Trash** checks the original Rust scan tokens for the selected files and a retained photo in each affected group. A changed file can block the operation. Files moved successfully leave the results, so you can continue reviewing the remaining groups. The app never empties Trash.

## How comparison works

The Rust scanner walks the selected folder. ImageIO decodes orientation-aware thumbnails up to 96 pixels on a background task. Each image contributes an 8 × 8 brightness pattern, mean color and aspect ratio. Accelerate compares brightness differences. An in-memory index of eight signature bands narrows the candidates. Each photo is compared to a group representative to avoid chaining unrelated edits together. Comparisons use no embedding model, network request, persistent thumbnail database or resident scanning service.

Visual matches are estimates. A scaled or lightly edited JPEG can match a PNG. Major crops, rotations or lighting changes can prevent matching. Some different pictures can look alike when reduced. Use exact duplicates for SHA-256 content comparison.

## Scope and resource limits

- Each scan compares up to 10,000 eligible file paths. If the limit appears, scan smaller subfolders separately. The scan can visit more entries while looking for photos.
- Supported inputs are single-image JPEG, PNG and HEIC/HEIF files. Files over 64 MiB, dimensions outside 24–32,768 pixels, PNG images over 14 megapixels and other images over 64 megapixels are skipped. Corrupt and very low-contrast files can also be skipped.
- The walker avoids hidden entries, Photos libraries, app packages, the user Library, symbolic and hard links, nested filesystems and offline placeholders. Scope exclusions do not all increment the skipped count. Export photos from a managed library before scanning them.
- Larger previews load serially on demand. Canceling a rescan leaves the previous result available. Leaving this tool stops comparison.
