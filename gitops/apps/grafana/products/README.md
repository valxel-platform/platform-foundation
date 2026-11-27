# Products in Grafana

One file per product, `<PRODUCT>.json`, written by the Valxel SDLC when it creates the product's
clusters (or by hand). After a change, run `scripts/grafana-products.py`: CI fails until
`../products.yaml` matches. The format is in that script and in docs/grafana.md.
