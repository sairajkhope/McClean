# Security policy

McClean is a pre-release desktop utility. Until the first stable release, fixes target the latest revision on main. Use the repository’s **Security → Report a vulnerability** for suspected vulnerabilities. If private reporting is unavailable, open a public issue asking for a private contact without disclosing the problem.

Include the McClean version, macOS version, architecture, affected operation and a minimal reproduction with disposable data. Remove account identifiers, personal paths, authentication material and file contents. Never upload live malware or cloud configurations.

## Boundaries

- Run as your own user. McClean neither needs root nor ships a privileged service. The app is outside the App Sandbox. Its helpers inherit access granted by macOS.
- A scan can miss changes, including files created and run before a notification arrives. Signature matches are advisory. Leave system protections enabled. The monitor cannot block execution.
- Review local and synced removals separately. Cloud deletion can affect other users and devices. Storage snapshots record sizes only. Restore points cover selected application bundles, excluding data and settings.
- Treat local accounts, the package managers, configured feeds and rclone as trusted. A process running as the same user could modify state or executables. OAuth files are permission-restricted and stored on disk in the user account.
- The review scope and remaining release checks are in [the audit notes](docs/audit.md).
