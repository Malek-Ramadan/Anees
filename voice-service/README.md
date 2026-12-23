# Optional Anees Voice gateway

Start this service only when you want remote operation. It receives text, returns a bounded answer and performs no computer actions. The client verifies HTTPS using system trust. Use a certificate trusted by the client and matching the configured hostname. Keep TLS and API keys outside the project. The manually entered gateway token must be different from an OpenAI API key.

## OpenAI

On the trusted server, set the environment variables OPENAI_API_KEY and ANEES_VOICE_APP_TOKEN using your secret manager. The application token must contain at least 32 characters. Run:

```sh
python3 voice-service/server.py --cert /path/to/cert.pem --key /path/to/key.pem
```

In Voice, select Connect remote mode, choose OpenAI and enter the HTTPS URL and gateway token. The default listener is loopback port 8443. Configure a routable HTTPS hostname only when needed. The gateway uses the GPT-6.1 Terra Responses API and limits one active request and 60 requests per hour. Each request can incur charges. Text and recent remote turns leave the device. No live audio or video streams use this gateway.

## Paired Mac

On the Mac, set only ANEES_VOICE_APP_TOKEN and use a certificate for the Mac hostname. Choose a specific LAN interface/address when the companion needs access. For example:

```sh
python3 voice-service/server.py --host YOUR_MAC_LAN_IP --cert /path/to/cert.pem --key /path/to/key.pem --local-app "$PWD/Anees.app/Contents/MacOS/Anees"
```

In Voice, select Paired Mac and enter that HTTPS address with port 8443 and the gateway token. Choose a supported local model. Model files must already be present beside the rebuilt Mac app. The gateway uses a dedicated one-shot inference process and the Mac Voice lock. A stopped request may continue until cancellation by the server timeout. No Mac desktop actions or local chat files are available to the gateway. Revoke access by stopping the gateway and rotating its token.

This is manual authenticated pairing. Automatic discovery, certificate provisioning, API streaming and a full-duplex cloud voice route are future work.

## Tests

```sh
python3 -B voice-service/test_server.py
```

Tests use a synthetic upstream on loopback. They make no paid requests. To stop the gateway press Ctrl-C in its terminal.
