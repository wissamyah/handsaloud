#!/usr/bin/env python3
"""A tiny stand-in for OpenRouter, for trying Handsaloud without a key or cost.

    python3 scripts/mock-openrouter.py
    HANDSALOUD_BASE_URL=http://127.0.0.1:8787/api/v1 OPENROUTER_API_KEY=mock swift run Handsaloud

It always answers the same way: points something out, then says it is finished.
"""
import json
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8787


class Server(ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        pass  # Pressing Stop closes the connection early. That is normal.


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def _json(self, body, status=200):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self._json({"data": {"usage": 0, "limit_remaining": 5.0, "is_free_tier": False}})

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path.endswith("/audio/speech"):
            print(f"speech: {request['model']}, voice {request.get('voice')}, {len(request['input'])} characters", flush=True)
            self._json({"error": {"message": "The stand-in has no voice."}}, status=503)
            return
        messages = request["messages"]
        turns = sum(m["role"] == "assistant" for m in messages)
        pictures = sum(
            part.get("type") == "image_url"
            for m in messages if isinstance(m.get("content"), list) for part in m["content"]
        )
        print(f"{request['model']}: {len(messages)} messages, {pictures} pictures, {len(request.get('tools', []))} tools", flush=True)

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        self.wfile.write(b": OPENROUTER PROCESSING\n\n")
        if turns == 0:
            self._say("Let me show you where that is. ")
            self._send({"tool_calls": [{"index": 0, "id": "call_1", "type": "function", "function": {
                "name": "mark", "arguments": json.dumps({"kind": "circle", "element": 1, "note": "This is the one."})}}]})
            self._finish("tool_calls")
        else:
            self._say("That is the control you were looking for. All done.")
            self._finish("stop")

    def _say(self, text):
        for word in text.split(" "):
            self._send({"content": word + " "})
            time.sleep(0.04)

    def _send(self, delta, reason=None, **extra):
        chunk = {"choices": [{"index": 0, "delta": delta, "finish_reason": reason}], **extra}
        self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
        self.wfile.flush()

    def _finish(self, reason):
        self._send({}, reason, usage={"prompt_tokens": 1200, "completion_tokens": 40, "cost": 0.0015})
        self.wfile.write(b"data: [DONE]\n\n")


if __name__ == "__main__":
    print(f"Listening on http://127.0.0.1:{PORT}/api/v1", flush=True)
    Server(("127.0.0.1", PORT), Handler).serve_forever()
