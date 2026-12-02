#!/usr/bin/env python3
"""Protocol integration checks against the real executable and an isolated library."""
import json
import pathlib
import select
import subprocess
import sys
import tempfile

binary = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/sift-mcp").resolve()

with tempfile.TemporaryDirectory(prefix="sift-mcp-test-") as root:
    settings_file = pathlib.Path(root) / "preferences.json"
    settings_file.write_text(json.dumps({"version": 1, "preferences": {"mcpEnabled": True, "mcpAllowAudio": True}}))
    requests = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "sift-test", "version": "1"}}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "list_recordings", "arguments": {}}},
        {"jsonrpc": "2.0", "id": 4, "method": "resources/list"},
        {"jsonrpc": "2.0", "id": 5, "method": "resources/read", "params": {"uri": "file:///etc/passwd"}},
        {"jsonrpc": "2.0", "id": 6, "method": "ping"},
    ]
    payload = "\n".join(json.dumps(row) for row in requests) + "\ninvalid json\n" + ("x" * (1024 * 1024 + 1)) + "\n" + json.dumps({"jsonrpc": "2.0", "id": 7, "method": "ping"}) + "\n"
    result = subprocess.run([str(binary), "--library", root], input=payload, text=True, capture_output=True, timeout=20)
    assert result.returncode == 0, result.stderr
    replies = [json.loads(line) for line in result.stdout.splitlines()]
    assert len(replies) == 9, replies
    by_id = {row["id"]: row for row in replies if row["id"] is not None}
    assert by_id[1]["result"]["protocolVersion"] == "2025-03-26"
    names = {row["name"] for row in by_id[2]["result"]["tools"]}
    assert {"list_recordings", "search_recordings", "get_recording", "get_transcript", "get_summary", "get_audio"} <= names
    assert "error" not in by_id[3], by_id[3]
    assert by_id[4]["result"]["resources"] == []
    assert "error" in by_id[5], "Arbitrary file URI was accepted"
    assert by_id[6]["result"] == {} and by_id[7]["result"] == {}
    assert any(row.get("error", {}).get("code") == -32700 for row in replies)
    assert any(row.get("error", {}).get("code") == -32600 for row in replies)
    # A real MCP client keeps stdin open. EOF-only tests cannot catch a buffering deadlock.
    process = subprocess.Popen([str(binary), "--library", root], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    try:
        process.stdin.write(json.dumps(requests[0]) + "\n")
        process.stdin.flush()
        ready, _, _ = select.select([process.stdout], [], [], 3)
        assert ready, "Initialize blocked while the client's stdin remained open"
        assert json.loads(process.stdout.readline())["id"] == 1
        process.stdin.write(json.dumps(requests[1]) + "\n" + json.dumps(requests[2]) + "\n")
        process.stdin.flush()
        ready, _, _ = select.select([process.stdout], [], [], 3)
        assert ready, "tools/list blocked on an open connection"
        discovery = json.loads(process.stdout.readline())
        assert discovery["id"] == 2 and discovery["result"]["tools"]
        settings_file.unlink()
        process.stdin.write(json.dumps(requests[2]) + "\n")
        process.stdin.flush()
        ready, _, _ = select.select([process.stdout], [], [], 3)
        assert ready, "Revoked tools/list blocked on an open connection"
        assert json.loads(process.stdout.readline())["error"]["code"] == -32003
    finally:
        process.stdin.close()
        process.wait(timeout=5)
    print("MCP integration: open-pipe handshake/tools, settings removal, notifications, library/resources, path boundary, malformed/oversized frames and recovery passed.")
