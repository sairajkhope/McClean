# Space Explorer map

Open **Space Explorer**, select a folder and scan. Switch from List to Map to compare the logical sizes of the immediate children. Search filters both views. The map uses the current report and reads no additional directory contents while drawing.

1. Select a tile to see its path and size. A partial size means the scan could not measure every entry. Use the magnifying glass to reveal it in Finder.
2. Choose **Explore** on a folder to open it in Space Explorer. Use **⌘[** to return to the previous report when available. A previous report can be out of date.
3. Choose **Find large files** to leave the map and scan that folder in Large Files. The app checks the folder identity and performs a fresh scan with the current size threshold. Review any results there. No map row is preselected for cleanup.

The map fits up to 24 tiles at a time. Its header shows the range and bytes represented when the current page covers only part of the report. Use the arrows for smaller or larger entries. Large differences in size can move smaller entries to another page to keep them legible. Percentages refer to the current page. List also includes empty or unmeasured entries with no area on the map.

A folder’s reported size can exceed the space recovered because of compressed data, shared storage or APFS clones. Large Files has its own scope and exclusions. System locations, applications, library contents, packages and hidden files can appear in Space Explorer even when they are outside the Large Files scan.
