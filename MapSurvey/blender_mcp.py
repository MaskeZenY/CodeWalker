"""Run a bounded Blender script via the supported MCP server."""
import json
import os
import subprocess


def execute(code, uvx, work):
    env = dict(os.environ, BLENDER_MCP_SAFE_MODE="1")
    if work:
        env.update(UV_CACHE_DIR=str(work / "cache"), UV_PYTHON_INSTALL_DIR=str(work / "python"))
    arguments = [uvx, "--python", "3.11", "mcp-for-blender@2.5.2", "--host", "127.0.0.1"]
    with subprocess.Popen(arguments, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          encoding="utf-8", env=env) as process:
        def request(method, params=None, request_id=None):
            message = {"jsonrpc": "2.0", "method": method}
            if params is not None:
                message["params"] = params
            if request_id is not None:
                message["id"] = request_id
            process.stdin.write(json.dumps(message) + "\n")
            process.stdin.flush()
            if request_id is not None:
                for line in process.stdout:
                    reply = json.loads(line)
                    if reply.get("id") == request_id:
                        if "error" in reply:
                            raise RuntimeError(reply["error"])
                        return reply["result"]
                raise RuntimeError(f"MCP closed before replying to {method}")

        try:
            request("initialize", {
                "protocolVersion": "2025-03-26", "capabilities": {},
                "clientInfo": {"name": "mapsurvey-cli", "version": "1.0"},
            }, 1)
            request("notifications/initialized")
            response = request("tools/call", {
                "name": "execute_blender_code", "arguments": {"code": code},
            }, 2)
            result = response.get("structuredContent", {}).get("result", "")
            for line in result.splitlines():
                if line.startswith("MAPSURVEY_RESULT "):
                    return json.loads(line.removeprefix("MAPSURVEY_RESULT "))
            raise RuntimeError(result or str(response.get("content", [])))
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
