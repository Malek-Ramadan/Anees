import http.client
import json
import threading
import ssl
import subprocess
import tempfile
from pathlib import Path
from unittest.mock import patch, MagicMock
import unittest
from server import Gateway, MODEL, validate, GatewayError, ask_openai


class GatewayTests(unittest.TestCase):
    def test_route_auth_and_validation(self):
        calls = []
        def upstream(messages):
            calls.append(messages)
            return "Fixture answer"
        server = Gateway(("127.0.0.1", 0), "fixture-token" * 4, upstream)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        def call(body, token):
            connection = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=5)
            try:
                connection.request("POST", "/voice/v1/turns", json.dumps(body),
                                   {"Content-Type": "application/json", "Authorization": "Bearer " + token})
                reply = connection.getresponse()
                return reply.status, json.loads(reply.read())
            finally:
                connection.close()
        body = {"messages": [{"role": "user", "content": "Fixture"}]}
        self.assertEqual(call(body, "bad")[0], 401)
        self.assertEqual(call({"messages": [{"role": "system", "content": "Fixture"}]}, server.token)[0], 400)
        self.assertEqual(call(body, server.token), (200, {"text": "Fixture answer", "model": MODEL}))
        self.assertEqual(len(calls), 1)

    def test_paired_model_allowlist(self):
        body = {"messages": [{"role": "user", "content": "Fixture"}], "model": "muse.iq2"}
        self.assertEqual(validate(body, True), body["messages"])
        body["model"] = "gpt-6.1-terra"
        with self.assertRaises(GatewayError):
            validate(body, True)

    def test_openai_response_without_network(self):
        opener = MagicMock()
        response = opener.open.return_value.__enter__.return_value
        response.read.return_value = json.dumps({
            "status": "completed",
            "output": [{"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "12"}]}],
        }).encode()
        with patch("urllib.request.build_opener", return_value=opener):
            self.assertEqual(ask_openai([{"role": "user", "content": "Fixture"}], "fake-key"), "12")
        request = opener.open.call_args.args[0]
        self.assertEqual(request.full_url, "https://api.openai.com/v1/responses")
        body = json.loads(request.data)
        self.assertEqual(body["model"], MODEL)
        self.assertFalse(body["store"])
        self.assertEqual(body["max_output_tokens"], 192)

    def test_tls_transport(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            cert, key, config = root / "cert.pem", root / "key.pem", root / "openssl.cnf"
            config.write_text("[req]\ndistinguished_name = dn\nprompt = no\nx509_extensions = ext\n[dn]\nCN=localhost\n[ext]\nsubjectAltName=DNS:localhost\n", encoding="utf-8")
            subprocess.run(["openssl", "req", "-x509", "-nodes", "-newkey", "rsa:2048", "-days", "1",
                            "-config", str(config), "-out", str(cert), "-keyout", str(key)],
                           check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            server = Gateway(("127.0.0.1", 0), "fixture-token"*4, lambda messages: "TLS fixture")
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(cert, key)
            server.socket = context.wrap_socket(server.socket, server_side=True)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                connection = http.client.HTTPSConnection("localhost", server.server_port,
                    context=ssl.create_default_context(cafile=str(cert)), timeout=5)
                connection.request("GET", "/voice/v1/capabilities", headers={"Authorization": "Bearer " + server.token})
                response = connection.getresponse()
                self.assertEqual(response.status, 200)
                self.assertEqual(json.loads(response.read())["model"], MODEL)
                connection.close()
            finally:
                server.shutdown()
                server.server_close()

    def test_boundaries(self):
        for body in ({}, {"messages": []}, {"messages": [{"role":"user", "content":"x"*16385}]},
                     {"messages": [{"role":"user", "content":"x", "action": "send"}]}):
            with self.assertRaises(GatewayError):
                validate(body)


if __name__ == "__main__":
    unittest.main()
