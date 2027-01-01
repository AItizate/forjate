# SearXNG

**GitHub:** [https://github.com/searxng/searxng](https://github.com/searxng/searxng) · **Licence:** AGPL-3.0-or-later. The component runs the unmodified upstream image. If you modify SearXNG and let users reach it over a network, the licence makes you offer them your source.

## Purpose in Architecture

`searxng` is a metasearch engine for other pods: one HTTP call queries several public search engines and returns merged JSON. It needs no API key. The queries leave the cluster, so do not send it data that must stay inside.

## Contract

- **Component:** `k8s/components/apps/search/searxng/`, a stateless Deployment, its ClusterIP Service and a generated ConfigMap. No Ingress, no PVC, no Valkey.
- **Request:** `GET http://searxng-service:8080/search?q=<query>&format=json`. Optional: `categories` (`general` by default, `it`, `science`), `engines`, `language`, `pageno`.
- **Response:** `results[]` with `url`, `title`, `content` and `engines`. Also read `unresponsive_engines`: a blocked engine still gives HTTP 200, with fewer results or none.
- **Secret:** the overlay supplies `searxng-secret` with the key `SEARXNG_SECRET` (any long random string). The pod does not start without it.
- **Resources:** requests 100m CPU and 192Mi, limit 512Mi.
- **Pod Security:** runs under `restricted`, as UID 977 with a read-only root filesystem. `/tmp` is an `emptyDir` for SQLite caches. The image also declares `/var/cache/searxng` as a volume, which containerd mounts writable; nothing was written there in the tests.

There is no authentication, and the limiter and bot detection are off: they exist to block scripts, which is what the clients are, and they need Valkey. Keep the Service internal.

## Customization via Overlays

- **Settings:** `configMapGenerator` with `name: searxng-config`, `behavior: replace` and your own `settings.yml`. Keep `json` in `search.formats`, or `format=json` returns 403.
- **Wikipedia and Wikidata:** off by default. Since Wikimedia asks for a contact, SearXNG refuses to load them without one. Add them to `keep_only` and set `general.contact_url` to your own contact.
- **Network policy:** add `search/searxng/network-policy` under `components:`. It admits only pods labelled `ait.aitizate.com/searxng-client: "true"`, in any namespace, and lets SearXNG reach cluster DNS and TCP 443 on public addresses.
  - It expects DNS pods labelled `k8s-app: kube-dns` in `kube-system`. Patch it if the cluster uses NodeLocal DNSCache.
  - It blocks private and link-local ranges. It cannot tell an internal service on a public address from the internet.
  - It needs a CNI that enforces NetworkPolicy.

## Engines

Tested on 2027-01-01 from one residential connection, 3 to 5 queries each. Engines block by source IP and change often, so expect other results from a datacenter.

| Result | Engines |
|---|---|
| On by default, answered | `duckduckgo`, `google cse`, `yahoo` (general), `stackoverflow`, `github` (it), `arxiv` (science) |
| Answered, left out | `mojeek` (upstream disables it: proof-of-work CAPTCHA), `bing` (loose matches, one empty answer), `bing news` (one parsing error), `google news` (some broken URLs), `mwmbl`, `wiby` (weak or empty answers), `hackernews`, `mdn`, `semantic scholar`, `openalex`, `crossref`, `pubmed`, `docker hub`, `wikinews` |
| Blocked | `brave`, `brave.news` (429), `google` (403 from the second query), `startpage` (CAPTCHA), `qwant`, `privacywall`, `searchmysite` (access denied), `duckduckgo news` (403 from the second query) |
| Broken | `yep` (404), `reuters` (401), `pypi` (always empty) |

- `google cse` needs no key because upstream ships the public search ID of a third-party site. It can stop working without notice.
- Eight queries at once made `duckduckgo` answer with a CAPTCHA, and SearXNG then suspends it for an hour. The other two kept answering. Clients should limit their own concurrency.

## Verification

Checked in k3d (k3s v1.35.5, amd64):

- the pod starts under enforced Pod Security `restricted`, with no ServiceAccount token;
- six general searches in a row returned 25 to 28 results each in 0.7 to 1.4 s, with all three general engines answering;
- memory peaked at 164 MB with eight parallel searches;
- with the network policy, a labelled pod in another namespace connects and an unlabelled one does not; SearXNG reaches public 443 and is refused on the Kubernetes API, the node, a link-local address and public port 80;
- replacing the ConfigMap from an overlay recreates the pod with the new engines.

Not checked: arm64, IPv6, other CNIs, several replicas, days of continuous use, and Wikipedia with a contact set.
