# ChaiNet measurement server

Run a separate instance in each region you control, behind an HTTPS reverse proxy. Each instance uses the same HTTP contract as the native app: `GET /ping` returns 200, `GET /__down?bytes=N` streams exactly N bytes, and `POST /__up` consumes its body and returns 200. Set `PUBLIC_BASE_URL`, `SERVER_ID`, `SERVER_CITY`, and optionally `SERVER_PROVIDER`, then run `npm start`. Port defaults to 8788. The server never retains uploaded bodies.

`GET /manifest.json` lists that instance. For multiple regions, host a JSON array containing each instance's descriptor at a single HTTPS manifest URL, then enter that URL in the app. Every descriptor must have `id`, `name`, `city`, `provider`, `downloadEndpoint`, `uploadEndpoint`, and `pingEndpoint`. Endpoints must use HTTPS. The app probes and ranks at most 12 entries and measures two independently reachable nodes in comparison mode. Hosting, TLS and bandwidth are the server operator's responsibility.
