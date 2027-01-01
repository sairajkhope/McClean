"""Run the MCP wire protocol against the local release CLI on generated files."""

import json
import os
import select
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from shlex import quote

BASE = Path(__file__).resolve().parents[1]
SERVER = BASE / "scripts/mcclean_mcp.py"
CLI = Path(
    os.environ.get("MCCLEAN_TEST_CLI", BASE / "target/release/mcclean")
).absolute()


class TestMCP(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name).resolve()
        self.home = self.work / "home"
        self.home.mkdir()
        self.root = self.work / "Project & café"
        self.root.mkdir()
        (self.work / "outside.bin").write_bytes(b"private")
        (self.root / "link").symlink_to(self.work / "outside.bin")
        self.serial = 0

    def start(self, *options, cli=CLI, home=None):
        self.proc = subprocess.Popen(
            [sys.executable, "-I", SERVER, "--cli", cli, "--root", self.root, *options],
            env={**os.environ, "HOME": str(home or self.home)},
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
        )
        self.addCleanup(self.close, self.proc)

    def close(self, proc):
        proc.stdin.close()
        try:
            proc.wait(timeout=4)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            self.fail("MCP server did not exit on EOF")
        finally:
            proc.stdout.close()
            diagnostics = proc.stderr.read()
            proc.stderr.close()
        self.assertEqual(proc.returncode, 0, diagnostics)
        self.assertEqual(diagnostics, b"")

    def read(self):
        self.assertTrue(
            select.select([self.proc.stdout], [], [], 10)[0], "No MCP response"
        )
        message = json.loads(self.proc.stdout.readline())
        self.assertEqual(message["jsonrpc"], "2.0")
        return message

    def notify(self, method, params=None, **extra):
        obj = {"jsonrpc": "2.0", "method": method, "params": params or {}, **extra}
        self.proc.stdin.write(json.dumps(obj).encode() + b"\n")

    def request(self, method, params=None):
        self.serial += 1
        self.notify(method, params, id=self.serial)
        reply = self.read()
        self.assertEqual(reply["id"], self.serial)
        return reply

    def initialize(self, version="2025-11-25"):
        info = self.request(
            "initialize",
            {
                "clientInfo": {"name": "integration", "version": "1"},
                "capabilities": {},
                "protocolVersion": version,
            },
        )["result"]
        self.assertIn("tools", info["capabilities"])
        self.notify("notifications/initialized")
        return info["protocolVersion"]

    def call(self, name, **arguments):
        return self.request("tools/call", {"name": name, "arguments": arguments})[
            "result"
        ]

    def report(self, name, **args):
        response = self.call(name, **args)
        self.assertIs(response["isError"], False)
        self.assertEqual(
            response["structuredContent"], json.loads(response["content"][0]["text"])
        )
        return response["structuredContent"]

    def test_negotiation_capabilities_and_disabled_tools(self):
        self.start()
        self.assertEqual(self.request("tools/list")["error"]["code"], -32600)
        self.assertEqual(self.initialize("future-version"), "2025-11-25")
        self.assertEqual(self.request("ping")["result"], {})
        tools = self.request("tools/list")["result"]["tools"]
        self.assertEqual(
            {tool["name"] for tool in tools},
            {"mcclean_space", "mcclean_large", "mcclean_cleanup_plan"},
        )
        for tool in tools:
            self.assertIs(tool["annotations"]["readOnlyHint"], True)
            self.assertIs(tool["inputSchema"]["additionalProperties"], False)
        for name in [
            "mcclean_search",
            "mcclean_duplicates",
            "mcclean_malware",
            "clean",
            "delete",
            "open",
            "verify",
            "smart",
            "../space",
        ]:
            reply = self.request("tools/call", {"name": name})
            self.assertEqual(reply["error"]["code"], -32602)
        self.assertEqual(self.request("other")["error"]["code"], -32601)

    def test_private_plan_and_locked_items(self):
        for project in ["private-name", "another"]:
            folder = self.root / project
            (folder / "target").mkdir(parents=True)
            (folder / "Cargo.toml").touch()
            (folder / "target/.rustc_info.json").touch()
            (folder / "target/program").write_bytes(b"example")
        (self.root / "another/target/.env").touch()
        self.start(home=self.work)
        self.initialize()
        report = self.report("mcclean_cleanup_plan")
        self.assertEqual(report["mode"], "dry-run")
        self.assertEqual(report["matched"], 2)
        self.assertEqual(report["matched_bytes"], 14)
        items = report["items"]
        self.assertEqual({entry["complete"] for entry in items}, {False, True})
        self.assertEqual(report["eligible"], sum(row["eligible"] for row in items))
        self.assertEqual(report["eligible"], 1)
        self.assertEqual(report["eligible_bytes"], 7)
        for entry in items:
            self.assertIn("review", entry)
            self.assertNotIn("id", entry)
            self.assertNotIn("reason", entry)
        for forbidden in [
            "private-name",
            "another",
            ".env",
            "/Users",
            "token",
            "identity",
        ]:
            self.assertNotIn(forbidden, json.dumps(report))
        preview = self.report("mcclean_cleanup_plan", limit=0)
        self.assertEqual(preview["eligible_bytes"], report["eligible_bytes"])
        self.assertEqual(preview["items"], [])
        totals = self.report("mcclean_space", limit=0)
        self.assertTrue(totals["truncated"])
        self.assertEqual(totals["matched_bytes"], 14)
        self.assertEqual(totals["items"], [])
        self.start()
        self.initialize()
        outside = self.report("mcclean_cleanup_plan")
        self.assertEqual(outside["matched"], 2)
        self.assertEqual(outside["eligible"], 0)
        self.assertEqual(outside["eligible_bytes"], 0)
        self.assertFalse(any(row["eligible"] for row in outside["items"]))
        self.assertEqual(
            (self.root / "another/target/program").read_bytes(), b"example"
        )

    def test_opt_in_paths_duplicates_and_content_boundaries(self):
        for name in ["Alpha ; (data).bin", "Beta.bin"]:
            (self.root / name).write_bytes(b"identical")
        self.start("--show-paths", "--allow-hashing")
        self.initialize()
        data = self.report("mcclean_search", query="ALPHA ; (data)")
        self.assertEqual(data["items"][0]["relative_path"], "Alpha ; (data).bin")
        self.assertNotIn(str(self.root), json.dumps(data))
        data = self.report("mcclean_large", min_bytes=1, limit=1)
        self.assertEqual(data["matched"], 2)
        self.assertTrue(data["truncated"])
        data = self.report("mcclean_duplicates")
        self.assertEqual([row["group"] for row in data["items"]], [1, 1])
        self.assertEqual(self.report("mcclean_search", query="outside")["matched"], 0)
        self.assertEqual(self.report("mcclean_search", query="link")["matched"], 0)
        self.start("--allow-hashing")
        self.initialize()
        private = self.report("mcclean_duplicates")
        self.assertEqual(private["matched"], 2)
        self.assertTrue(all("relative_path" not in row for row in private["items"]))
        self.assertEqual(
            self.request("tools/call", {"name": "mcclean_search"})["error"]["code"],
            -32602,
        )

    def test_bounded_errors_and_root_replacement(self):
        self.start("--show-paths")
        self.initialize()
        for inputs in [
            {"path": ".."},
            {"limit": 21},
            {"limit": True},
            {"limit": -1},
            {"limit": "1"},
            {"min_bytes": 0},
            {"min_bytes": 2**64},
        ]:
            self.assertTrue(self.call("mcclean_large", **inputs)["isError"])
        for query in ["", "--version", "x" * 129, "\x00", 3, None]:
            self.assertTrue(self.call("mcclean_search", query=query)["isError"])
        self.root.rename(self.work / "old")
        self.root.mkdir()
        result = self.call("mcclean_space")
        self.assertTrue(result["isError"])
        self.assertNotIn(str(self.root), json.dumps(result))

    def test_reject_bad_framing_and_preserve_session(self):
        self.start()
        for frame in [b"{broken", b"[]", b"x" * 70000, b"\xff"]:
            self.proc.stdin.write(frame + b"\n")
            self.assertIn("error", self.read())
        self.assertEqual(self.initialize("2024-11-05"), "2024-11-05")
        response = self.call("mcclean_space")
        self.assertNotIn("structuredContent", response)
        self.assertEqual(json.loads(response["content"][0]["text"])["matched"], 0)

    def fake_cli(self, body):
        cli = self.work / "synthetic"
        cli.write_text("#!/bin/sh\n" + body + "\n")
        cli.chmod(0o700)
        return cli

    def fixture_cli(self, args, payload):
        checks = [f'[ "$#" -eq {len(args)} ]']
        checks.extend(
            f'[ "${i}" = {quote(str(arg))} ]' for i, arg in enumerate(args, start=1)
        )
        return self.fake_cli(
            " && ".join(checks)
            + " || exit 2\n"
            + "printf '%s\\n' "
            + quote(json.dumps(payload))
        )

    def test_preview_has_fixed_scope_no_ids_and_no_mutating_arguments(self):
        args = [
            "clean",
            "--developer",
            self.root,
            "--dry-run",
            "--limit",
            "2",
            "--json",
        ]
        payload = {
            "schema_version": 1,
            "ok": True,
            "command": "clean",
            "mode": "dry-run",
            "scope": "developer",
            "root": str(self.root),
            "matched": 2,
            "matched_bytes": 23,
            "eligible": 1,
            "eligible_bytes": 18,
            "offset": 0,
            "returned": 2,
            "visited": 3,
            "skipped": 0,
            "items": [
                {
                    "kind": "Rust builds",
                    "path": str(self.root / "target"),
                    "bytes": 18,
                    "eligible": True,
                    "id": "f" * 64,
                },
                {
                    "kind": "Node dependencies",
                    "path": str(self.root / "node_modules"),
                    "bytes": 5,
                    "complete": True,
                    "eligible": False,
                    "reason": "sensitive exclusion",
                },
            ],
        }
        self.start("--show-paths", cli=self.fixture_cli(args, payload))
        self.initialize()
        name = "mcclean_cleanup_plan"
        for key in ("apply", "yes", "interactive", "scope", "developer", "root", "id"):
            self.assertTrue(self.call(name, **{key: "anything"})["isError"])
        report = self.report(name, limit=2)
        self.assertEqual(report["eligible"], 1)
        self.assertEqual(report["eligible_bytes"], 18)
        first, second = report["items"]
        self.assertEqual(first["relative_path"], "target")
        self.assertTrue(first["complete"] and first["eligible"])
        self.assertTrue(second["complete"])
        self.assertFalse(second["eligible"])
        self.assertIn("ineligible", second["review"])
        for forbidden in (str(self.root), "sensitive exclusion", "f" * 64):
            self.assertNotIn(forbidden, json.dumps(report))
        self.fixture_cli([*args[:-2], "0", "--json"], payload)
        overflow = self.call(name, limit=0)
        self.assertTrue(overflow["isError"])
        self.assertNotIn("node_modules", json.dumps(overflow))
        for invalid in (
            {"mode": "apply"},
            {"scope": "cleanup"},
            {"root": str(self.work)},
            {"eligible_bytes": 24},
            {"eligible": True},
        ):
            self.fixture_cli(args, {**payload, **invalid})
            self.assertTrue(self.call(name, limit=2)["isError"])
        payload["items"][0]["path"] = str(self.root / "../outside.bin")
        self.fixture_cli(args, payload)
        self.assertTrue(self.call(name, limit=2)["isError"])

    def test_opt_in_malware_discloses_only_match_summary(self):
        args = ["malware", self.root, "--limit", "10", "--json"]
        payload = {
            "schema_version": 1,
            "ok": True,
            "command": "malware",
            "signatures": 20,
            "matched": 1,
            "matched_bytes": 18,
            "returned": 1,
            "visited": 2,
            "skipped": 1,
            "items": [
                {
                    "kind": "private rule name",
                    "path": str(self.root / "private-file"),
                    "bytes": 18,
                    "complete": True,
                    "identity": "private identity",
                }
            ],
        }
        self.start("--allow-malware", cli=self.fixture_cli(args, payload))
        self.initialize()
        tool_names = {t["name"] for t in self.request("tools/list")["result"]["tools"]}
        self.assertIn("mcclean_malware", tool_names)
        self.assertNotIn("mcclean_duplicates", tool_names)
        self.assertNotIn("mcclean_search", tool_names)
        for arg in ({"root": "/"}, {"engine": "clamav"}, {"quarantine": True}):
            self.assertTrue(self.call("mcclean_malware", **arg)["isError"])
        report = self.report("mcclean_malware")
        self.assertNotIn("private", json.dumps(report))
        self.assertEqual(report["signatures"], 20)
        self.assertEqual(report["items"][0]["kind"], "Possible match")
        self.assertEqual(report["skipped"], 1)
        self.fixture_cli(args, {**payload, "signatures": 0})
        self.assertTrue(self.call("mcclean_malware")["isError"])

    def test_root_must_be_explicit_and_narrow(self):
        alias = self.work / "alias"
        alias.symlink_to(self.root)
        for path in [alias, Path.home(), Path("/"), Path(".")]:
            result = subprocess.run(
                [sys.executable, "-I", SERVER, "--cli", CLI, "--root", path],
                capture_output=True,
                stdin=subprocess.DEVNULL,
                timeout=5,
                check=False,
            )
            self.assertEqual(result.returncode, 2)
            self.assertEqual(result.stdout, b"")

    def test_incompatible_or_failed_cli_isolated_from_the_client(self):
        cli = self.fake_cli("echo personal-secret >&2; echo '{}'")
        self.start(cli=cli)
        self.initialize()
        result = self.call("mcclean_space")
        self.assertTrue(result["isError"])
        self.assertNotIn("personal-secret", json.dumps(result))
        cli.rename(self.work / "old-cli")
        self.fake_cli("exit 1")
        self.assertIn("restart", self.call("mcclean_space")["content"][0]["text"])

    def test_cancel_and_shutdown_interrupt_slow_scans(self):
        self.start(cli=self.fake_cli("exec /bin/sleep 45"))
        self.initialize()
        self.notify("tools/call", {"name": "mcclean_space"}, id="slow")
        self.assertTrue(self.call("mcclean_space")["isError"])
        self.assertEqual(self.request("ping")["result"], {})
        self.notify("notifications/cancelled", {"requestId": "slow"})
        self.assertEqual(self.request("ping")["result"], {})
        self.notify("tools/call", {"name": "mcclean_space"}, id="interrupted")
        self.assertEqual(self.request("ping")["result"], {})

    def test_large_or_invalid_output_cannot_disclose_diagnostics(self):
        cli = self.fake_cli(
            "echo personal-secret >&2; /usr/bin/head -c 280000 /dev/zero"
        )
        self.start(cli=cli)
        self.initialize()
        result = self.call("mcclean_space")
        self.assertTrue(result["isError"])
        self.assertNotIn("personal-secret", json.dumps(result))
        self.assertEqual(self.request("ping")["result"], {})


if __name__ == "__main__":
    unittest.main()
