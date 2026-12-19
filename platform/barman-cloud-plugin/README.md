# Barman Cloud plugin (CNPG-I)

Pinned release v0.16.0 of cloudnative-pg/plugin-barman-cloud (requires CNPG >= 1.30; cluster runs 1.30.0).
Installed in cnpg-system, same namespace as the operator. Needs cert-manager.

Install / upgrade: kubectl apply -f platform/barman-cloud-plugin/manifest-v0.16.0.yaml
Rollback: kubectl delete -f platform/barman-cloud-plugin/manifest-v0.16.0.yaml (only if no ObjectStore exists).

No cluster has backup enabled through this plugin yet. Production backup waits until prod exists.
