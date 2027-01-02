# Wiki log

Append-only history of this wiki. Every entry starts with
`## [YYYY-MM-DD] <type> | <detail>` so it stays parseable:

```sh
grep "^## \[" wiki/log.md | tail -5
```

Types: `compile`, `concept`, `lint`, `query`.

## [2026-08-27] compile | 92 page(s) changed — 5 base, 74 component, 12 overlay
## [2026-08-27] compile | 92 page(s) changed — 5 base, 74 component, 12 overlay
## [2026-08-27] compile | 1 page(s) changed — 5 base, 74 component, 12 overlay
## [2026-08-27] compile | 22 page(s) changed — 5 base, 74 component, 12 overlay
## [2026-09-02] compile | 1 page(s) changed — 5 base, 74 component, 12 overlay
## [2026-10-28] compile | 10 page(s) changed — 5 base, 79 component, 14 overlay
## [2026-10-28] compile | 4 page(s) changed — 5 base, 79 component, 14 overlay
## [2026-10-28] concept | secret strategy: openbao as fifth mechanism, recommended pairing with external-secrets, vault deprecated
## [2026-10-28] compile | 57 page(s) changed — components:/transformers: and namespaces/ sub-kustomizations count as consumers, kinds and images only from listed files (#19)

## [2026-10-02] catalog | wiki/catalog.json added — compiled from k8s/components + catalog-overrides.yaml
## [2026-10-09] compile | 19 page(s) changed — 5 base, 74 component, 17 overlay
## [2026-10-21] compile | 4 page(s) changed — 5 base, 74 component, 17 overlay
## [2026-10-21] compile | 2 page(s) changed — 5 base, 74 component, 17 overlay
## [2026-10-21] compile | 3 page(s) changed — 5 base, 74 component, 17 overlay
## [2026-10-29] compile | 22 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-29] compile | 10 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-29] compile | 9 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-29] compile | 1 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-29] compile | 1 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-29] compile | 1 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-29] compile | 19 page(s) changed — 5 base, 79 component, 20 overlay
## [2026-10-29] compile | 2 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-30] compile | 5 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-30] compile | 1 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-30] compile | 1 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-30] compile | 1 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-30] compile | 3 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-31] compile | 1 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-31] compile | 2 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-10-31] compile | 3 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-11-05] compile | 10 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-11-06] compile | 3 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-11-06] compile | 3 page(s) changed — 5 base, 79 component, 19 overlay
## [2026-11-06] compile | 7 page(s) changed — 5 base, 80 component, 19 overlay
## [2026-11-06] compile | 5 page(s) changed — 5 base, 80 component, 19 overlay
## [2026-11-06] compile | 1 page(s) changed — 5 base, 80 component, 19 overlay
## [2026-11-07] compile | 104 page(s) changed — 5 base, 80 component, 19 overlay (source_hash added)
## [2026-11-07] compile | 1 page(s) changed — 5 base, 80 component, 19 overlay
## [2026-11-08] compile | 3 page(s) changed — 5 base, 80 component, 19 overlay
## [2026-11-08] compile | 2 page(s) changed — 5 base, 80 component, 19 overlay
## [2026-11-08] compile | 9 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-08] compile | 2 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-08] compile | 2 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-10] compile | 5 page(s) changed — 5 base, 81 component, 19 overlay
## [2026-11-10] compile | 4 page(s) changed — 5 base, 81 component, 19 overlay
## [2026-11-10] compile | 4 page(s) changed — 5 base, 81 component, 19 overlay
## [2026-11-11] compile | 2 page(s) changed — 5 base, 87 component, 19 overlay
## [2026-11-11] compile | 11 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-11] compile | 3 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-12] compile | 8 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-12] compile | 2 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-12] compile | 5 page(s) changed — 5 base, 85 component, 19 overlay
## [2026-11-12] compile | 3 page(s) changed — 5 base, 85 component, 19 overlay
## [2026-11-14] compile | 2 page(s) changed — 5 base, 85 component, 19 overlay
## [2026-11-14] compile | 2 page(s) changed — 5 base, 85 component, 19 overlay
## [2026-11-24] compile | 6 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-24] compile | 1 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-28] compile | 5 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-28] compile | 2 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-11-28] compile | 2 page(s) changed — 5 base, 86 component, 19 overlay
## [2026-12-13] compile | 5 page(s) changed — 5 base, 87 component, 24 overlay
## [2026-12-13] compile | 6 page(s) changed — 5 base, 87 component, 25 overlay
## [2026-12-13] compile | 1 page(s) changed — 5 base, 87 component, 25 overlay
## [2026-12-25] compile | 7 page(s) changed — 5 base, 88 component, 19 overlay
## [2026-12-31] compile | 2 page(s) changed — 5 base, 88 component, 19 overlay
## [2027-01-01] compile | 6 page(s) changed — 5 base, 90 component, 19 overlay
## [2027-01-01] compile | 4 page(s) changed — 5 base, 90 component, 19 overlay
## [2027-01-01] compile | 5 page(s) changed — 5 base, 90 component, 19 overlay
## [2027-01-01] compile | 4 page(s) changed — 5 base, 91 component, 25 overlay
## [2027-01-01] compile | 6 page(s) changed — 5 base, 92 component, 19 overlay
## [2027-01-01] compile | 6 page(s) changed — 5 base, 93 component, 25 overlay
## [2027-01-01] compile | 1 page(s) changed — 5 base, 93 component, 25 overlay
## [2027-01-01] compile | 1 page(s) changed — 5 base, 93 component, 25 overlay
## [2027-01-01] compile | 4 page(s) changed — 5 base, 93 component, 25 overlay
## [2027-01-01] compile | 2 page(s) changed — 5 base, 93 component, 25 overlay
## [2027-01-01] compile | 2 page(s) changed — 5 base, 93 component, 25 overlay
## [2027-01-01] compile | 1 page(s) changed — 5 base, 93 component, 25 overlay
## [2027-01-01] compile | 3 page(s) changed — 5 base, 93 component, 25 overlay
## [2027-01-01] compile | 3 page(s) changed — 5 base, 93 component, 25 overlay
## [2027-01-01] compile | 3 page(s) changed — 5 base, 93 component, 25 overlay
## [2027-01-01] compile | 2 page(s) changed — 5 base, 96 component, 25 overlay
## [2027-01-01] compile | 2 page(s) changed — 5 base, 96 component, 25 overlay
## [2027-01-01] compile | 5 page(s) changed — 5 base, 96 component, 28 overlay
## [2027-01-01] compile | 1 page(s) changed — 5 base, 96 component, 28 overlay
## [2027-01-01] compile | 1 page(s) changed — 5 base, 96 component, 28 overlay
## [2027-01-02] compile | 1 page(s) changed — 5 base, 96 component, 28 overlay
## [2027-01-02] compile | 1 page(s) changed — 5 base, 96 component, 28 overlay
