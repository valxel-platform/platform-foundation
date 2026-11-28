# Products in Grafana and MLflow

One file per product, `<PRODUCT>.json`, written by the Valxel SDLC when it creates the product's
clusters (or by hand): its id, its OpenChoreo project, and where each plane's metrics are. After a
change, run `scripts/grafana-products.py`: CI fails until what it writes (`../products.yaml`, each
AWS plane's MLflows in `gitops/apps/mlflow/<plane>/products.yaml`, and the collector's routes)
matches. Who may open a product's dashboards and agent traces isn't here: that's the tool's Support
page. The format is in that script and in docs/grafana.md.
