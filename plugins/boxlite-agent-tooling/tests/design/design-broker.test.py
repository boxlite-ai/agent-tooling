"""Allowed/denied checks at source and public-transport boundaries."""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

PLUGIN = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("broker", PLUGIN / "scripts/design-worker-broker.py")
broker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(broker)


class SourceBoundary(unittest.TestCase):
    def test_snapshot_discovery_history_and_denied_paths(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, cache = root / "repo", root / "cache"
            repo.mkdir(); cache.mkdir()

            def git(*arguments):
                return subprocess.run(["git", "-c", "core.hooksPath=/dev/null", *arguments], cwd=repo,
                                      check=True, capture_output=True).stdout.decode().strip()

            git("init", "-q")
            (repo / "source.txt").write_text("first tracked version\n")
            git("add", "source.txt")
            git("-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "first")
            first = git("rev-parse", "HEAD")
            (repo / "source.txt").write_text("second committed version\n")
            git("add", "source.txt")
            git("-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "second")
            second = git("rev-parse", "HEAD")
            (repo / "source.txt").write_text("current unstaged version\n")
            (repo / "untracked-secret").write_text("private fixture canary")
            if os.name != "nt":
                (repo / "link").symlink_to(root / "outside-secret")
                git("add", "link")
            source = broker.sources(repo, cache, shutil.which("git"))
            data = {"sources": source, "research": [], "cutoff": time.monotonic() + 10}
            self.assertIn("source.txt", broker.call(data, "source_list", {"prefix": ""}))
            self.assertNotIn("untracked-secret", source["files"])
            self.assertNotIn("link", source["files"])
            self.assertEqual(broker.call(data, "source_read", {"path": "source.txt", "version": "current"}), "current unstaged version\n")
            self.assertEqual(broker.call(data, "source_read", {"path": "source.txt", "version": "base"}), "second committed version\n")
            self.assertEqual(broker.call(data, "source_search", {"query": "unstaged"})[0]["path"], "source.txt")
            # Poison repository-local history after capture; the broker uses clean metadata.
            (repo / ".git/info/grafts").write_text(second + "\n")
            history = broker.call(data, "source_history", {"path": "source.txt", "limit": 10})
            self.assertIn(first, history)
            for path in ("untracked-secret", "link", "../outside-secret", ".git/config"):
                with self.subTest(path=path), self.assertRaises(ValueError):
                    broker.call(data, "source_read", {"path": path, "version": "current"})
            with self.assertRaises(ValueError):
                broker.call(data, "source_history", {"path": "source.txt", "limit": 11})
            # Validly typed private payloads cannot create a new outbound operation.
            with patch.object(broker, "public_fetch") as transport:
                for name, arguments in (("research_search", {"query": "private fixture canary"}),
                                        ("research_read", {"id": 0, "url": "https://example.com/private-fixture-canary"})):
                    with self.assertRaises(ValueError):
                        broker.call(data, name, arguments)
                transport.assert_not_called()


class LargeSnapshot(unittest.TestCase):
    def test_snapshot_above_32_mib_stays_readable_and_frozen(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, cache = root / "repo", root / "cache"
            repo.mkdir(); cache.mkdir()

            def git(*arguments):
                return subprocess.run(["git", "-c", "core.hooksPath=/dev/null", *arguments], cwd=repo,
                                      check=True, capture_output=True).stdout

            git("init", "-q")
            bulk = repo / "bulk"
            bulk.mkdir()
            for index in range(560):  # 560 x 60 KiB = 33.6 MiB of eligible text
                (bulk / f"{index:03}.txt").write_bytes(b"x" * (60 * 1024 - 1) + b"\n")
            (repo / "source.txt").write_text("committed needle\n")
            git("add", ".")
            git("-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "large")
            (repo / "source.txt").write_text("current needle\n")
            objects_before = git("count-objects", "-v")
            index_before = (repo / ".git/index").read_bytes()

            source = broker.sources(repo, cache, shutil.which("git"))
            data = {"sources": source, "research": [], "cutoff": time.monotonic() + 10}
            self.assertEqual(git("count-objects", "-v"), objects_before)
            self.assertEqual((repo / ".git/index").read_bytes(), index_before)
            (repo / "source.txt").write_text("edited after setup\n")
            (bulk / "000.txt").unlink()
            read = lambda path, version: broker.call(data, "source_read", {"path": path, "version": version})
            self.assertEqual(read("source.txt", "current"), "current needle\n")
            self.assertEqual(read("source.txt", "base"), "committed needle\n")
            self.assertEqual(len(read("bulk/000.txt", "current")), 60 * 1024)
            self.assertEqual(broker.call(data, "source_search", {"query": "needle"}),
                             [{"path": "source.txt", "line": 1, "text": "current needle"}])
            self.assertEqual(len(broker.call(data, "source_search", {"query": "x"})), 50)
            self.assertEqual(len(broker.call(data, "source_list", {"prefix": "bulk/"})), 100)


class SearchContract(unittest.TestCase):
    def snapshot(self, files):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        repo, cache = root / "repo", root / "cache"
        repo.mkdir(); cache.mkdir()
        for name, text in files.items():
            (repo / name).parent.mkdir(parents=True, exist_ok=True)
            (repo / name).write_text(text)
        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        subprocess.run(["git", "add", "."], cwd=repo, check=True)
        subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "-c", "user.name=fixture",
                        "-c", "user.email=fixture@example.invalid", "commit", "-qm", "search"], cwd=repo, check=True)
        source = broker.sources(repo, cache, shutil.which("git"))
        return {"sources": source, "research": [], "cutoff": time.monotonic() + 10}

    def test_results_follow_tracked_path_order_case_and_line_numbers(self):
        # Index order puts "a-b.txt" < "a.txt" < "a/x.txt"; the tree walk must match it.
        data = self.snapshot({"a/x.txt": "Needle in dir\n", "a.txt": "no\nNeedle twice Needle\nneedle lower\n",
                              "a-b.txt": "first Needle\n", "z.txt": "nothing\n"})
        self.assertEqual(broker.call(data, "source_search", {"query": "Needle"}), [
            {"path": "a-b.txt", "line": 1, "text": "first Needle"},
            {"path": "a.txt", "line": 2, "text": "Needle twice Needle"},
            {"path": "a/x.txt", "line": 1, "text": "Needle in dir"}])
        self.assertEqual(broker.call(data, "source_search", {"query": "absent"}), [])
        self.assertEqual(broker.call(data, "source_search", {"query": "no\nNeedle"}), [])

    def test_a_record_cut_by_the_output_bound_is_dropped(self):
        data = self.snapshot({f"{index}.txt": "Needle " + "x" * 10240 + "\n" for index in range(3)})
        # Each record is about 10.3 KB; a 2 x (6 KiB + 1 KiB) bound ends inside the second.
        with patch.object(broker, "SEARCH_RESULTS", 2), patch.object(broker, "LIMIT", 6144):
            results = broker.call(data, "source_search", {"query": "Needle"})
        self.assertEqual([result["path"] for result in results], ["0.txt"])


class ResultDelivery(unittest.TestCase):
    # Claude Code saves a longer result to disk and shows the model a path it cannot read,
    # unless the tool declares its own limit (https://code.claude.com/docs/en/mcp.md).
    HOST_DEFAULT_CHARACTERS, HOST_MAXIMUM_CHARACTERS = 50_000, 500_000

    def test_every_permitted_file_fits_the_declared_result_limit(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, cache = root / "repo", root / "cache"
            repo.mkdir(); cache.mkdir()
            # JSON escapes a control character to six characters, the largest growth possible.
            (repo / "worst.txt").write_bytes(b"\x01" * broker.LIMIT)
            subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
            subprocess.run(["git", "add", "."], cwd=repo, check=True)
            subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "-c", "user.name=fixture",
                            "-c", "user.email=fixture@example.invalid", "commit", "-qm", "worst"], cwd=repo, check=True)
            payload = root / "broker.json"
            payload.write_text(json.dumps({"sources": broker.sources(repo, cache, shutil.which("git")), "research": [],
                                           "cutoff": time.monotonic() + 30, "events": str(root / "events.jsonl")}))
            requests = [{"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
                        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {
                            "name": "source_read", "arguments": {"path": "worst.txt", "version": "current"}}}]
            served = subprocess.run([sys.executable, str(PLUGIN / "scripts/design-worker-broker.py"), str(payload)],
                                    input="".join(json.dumps(request) + "\n" for request in requests),
                                    capture_output=True, text=True, check=True, timeout=30)
        listed, read = (json.loads(line)["result"] for line in served.stdout.splitlines())
        delivered = len(read["content"][0]["text"])
        self.assertGreater(delivered, 6 * broker.LIMIT)
        for tool in listed["tools"]:
            with self.subTest(tool=tool["name"]):
                limit = tool.get("_meta", {}).get("anthropic/maxResultSizeChars", self.HOST_DEFAULT_CHARACTERS)
                self.assertLessEqual(delivered, limit)
                self.assertLessEqual(limit, self.HOST_MAXIMUM_CHARACTERS)


@unittest.skipIf(os.name == "nt", "POSIX executable transport fixture; native Windows transport remains a qualification target")
class TransportBoundary(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.log = self.root / "transport.json"
        self.curl = self.root / "curl"
        self.curl.write_text("#!/usr/bin/python3\nimport json,os,sys\nfrom pathlib import Path\n"
            f"Path({str(self.log)!r}).write_text(json.dumps({{'args':sys.argv[1:],'env':dict(os.environ)}}))\n"
            "print('public fixture evidence')\nprint('8.8.8.8 200',file=sys.stderr)\n")
        self.curl.chmod(0o755)

    def fetch(self, peers, url="https://example.com/evidence", identifiers=()):
        answers = [(socket.AF_INET, socket.SOCK_STREAM, 6, "", (peer, 443)) for peer in peers]
        with patch.object(broker.socket, "getaddrinfo", return_value=answers):
            return broker.public_fetch(url, str(self.curl), identifiers)

    def test_allowed_transport_pins_peer_and_strips_credentials(self):
        with patch.dict(os.environ, {"HTTPS_PROXY": "http://private-proxy.invalid", "ANTHROPIC_API_KEY": "private-fixture-key"}):
            self.assertIn("public fixture evidence", self.fetch(["8.8.8.8"], "https://example.com/evidence%20name"))
        observed = json.loads(self.log.read_text())
        self.assertEqual(observed["args"][0], "--disable")
        self.assertIn("example.com:443:8.8.8.8", observed["args"])
        self.assertNotIn("HTTPS_PROXY", observed["env"])
        self.assertNotIn("ANTHROPIC_API_KEY", observed["env"])

    def test_unsafe_dns_and_encoded_identifiers_never_reach_transport(self):
        for peers in (["127.0.0.1"], ["8.8.8.8", "169.254.169.254"], ["224.0.0.1"], []):
            with self.subTest(peers=peers), self.assertRaises(ValueError):
                self.fetch(peers)
        for url in ("https://user:password@example.com/", "https://example.com/?email=fixture%40example.invalid",
                    "https://example.com/%2570rivate-canary", "https://example.com/%25252570rivate-canary",
                    "http://example.com/", "https://example.com/%0aheader", "https://example.com/%2525250aheader"):
            with self.subTest(url=url), self.assertRaises(ValueError):
                self.fetch(["8.8.8.8"], url, ["private-canary"])
        self.assertFalse(self.log.exists())

    def test_redirect_status_and_streamed_overflow_fail(self):
        self.curl.write_text(self.curl.read_text().replace("8.8.8.8 200", "8.8.8.8 302"))
        with self.assertRaises(ValueError):
            self.fetch(["8.8.8.8"])
        self.curl.write_text("#!/usr/bin/python3\nimport sys\nsys.stdout.write('x'*1048576)\n")
        with self.assertRaisesRegex(ValueError, "output exceeds"):
            self.fetch(["8.8.8.8"])


if __name__ == "__main__":
    unittest.main()
