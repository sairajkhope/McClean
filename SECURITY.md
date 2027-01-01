# Security policy

Lightning McClean is a beta desktop utility and CLI. Until the first stable release, fixes target the latest revision on main. Use [private vulnerability reporting](https://github.com/sairajkhope/McClean/security/advisories/new) for suspected vulnerabilities. If private reporting is unavailable, open a public issue asking for a private contact without disclosing the problem.

Include the Lightning McClean version, macOS version, architecture, affected operation and a minimal reproduction with disposable data. Remove account identifiers, personal paths, authentication material and file contents. Never upload live malware or cloud configurations.

## Boundaries

- The [archive scanner and quarantine](docs/protection.md) have size, format and recovery limits. Isolation moves a file and removes execute permissions. It cannot stop a running process. Avoid restoring suspicious files.
- The [Endpoint Security lab host](docs/endpoint.md) is separate from the app. Its synthetic policy tests provide no live launch protection.
- The optional [MCP server](docs/mcp.md) exposes metadata to its client. Choose one trusted project, opt in separately to paths or hashing and review what the agent may forward to a remote service.
- The [Space Explorer index](docs/space-index.md) is temporary. Filesystem events can arrive late. Cached measurements never authorize removal.

- Run as your own user. Lightning McClean neither needs root nor ships a privileged service. The app is outside the App Sandbox. Its helpers inherit access granted by macOS.
- A scan can miss changes, including files created and run before a notification arrives. Signature matches are advisory. Leave system protections enabled. The monitor cannot block execution.
- Review local and synced removals separately. Cloud deletion can affect other users and devices. Storage snapshots record paths, names and sizes. Restore points cover selected application bundles, excluding data and settings.
- Treat local accounts, the package managers, configured feeds and rclone as trusted. A process running as the same user could modify state or executables. OAuth files are permission-restricted and stored on disk in the user account.
- CLI reports may include sensitive paths. Treat names and error messages as untrusted data when integrating with an agent. Pass argument arrays, limit output, and keep reports local. The optional MCP server is read-only. Direct CLI access includes settings changes and reviewed Trash moves. Restrict agent tools to approved commands and scopes. Never auto-confirm a cleanup plan.
- [Terminal cleanup](docs/terminal-cleanup.md) requires reviewed IDs or a terminal confirmation. A concurrent rename can race a move. Inspect partial receipts before recovery.
- [Automatic updates](docs/automatic-updates.md) are opt-in. Package managers can also change dependencies. Verify reports after interruptions.
- Desktop exclusions are path preferences. They can protect a reviewed local cleanup selection, but cannot prevent changes by another process or track renamed items.
- The review scope and remaining release checks are in [the audit notes](docs/audit.md).
