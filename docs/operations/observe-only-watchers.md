# Observe-only watchers (safe for live BPs)

These jobs **never restart** `cardano-node`, and never write `config.json`,
`topology.json`, or the chain DB. They only `kubectl exec` read-only queries /
`find` audits and optionally post to Discord.

| Job | Manifest | Schedule | What it does |
|-----|----------|----------|--------------|
| Pool params watch | `chains/cardano/k3s/pool-params-watcher.yaml` | hourly `:17` SILEM / `:19` VOLCY | Watches `futurePoolParams` → active; notifies on transition (both pools, all nets) |
| BP key audit | `chains/cardano/k3s/bp-key-audit.yaml` | daily `06:30+` | Fails if sensitive `*.skey` plaintext on a BP |
| Relay offline | `chains/cardano/k3s/relay-offline-watcher.yaml` | every 5m | TCP probes public relays; Discord on DOWN / recovery |

CLI helper (same logic, no CronJob):

```bash
chmod +x scripts/health/watch-pool-params.sh
./scripts/health/watch-pool-params.sh \
  --namespace cardano-silem \
  --deploy cardano-silem \
  --pool-id pool1yze2j2m286u2evnsphkaz3uyx805wxrg9qqn9ftns43kypl45kq \
  --network mainnet \
  --expected-meta-hash eb554fab445cb0c7ce65ee6122eb40f68c258e50893f39dac4c4e8a28ef67074
```

## Apply

`main1` has `cardano-*`; `main2` has `preview-bp` / `preprod-bp`. Multi-doc YAML will
error on the other host’s namespaces — that is expected; only matching docs apply.

```bash
# main1 — mainnet BPs
ssh main1 'sudo k3s kubectl apply -f -' < chains/cardano/k3s/pool-params-watcher.yaml
ssh main1 'sudo k3s kubectl apply -f -' < chains/cardano/k3s/bp-key-audit.yaml

# main2 — preview / preprod BPs (same files; cardano-* docs NotFound there)
ssh main2 'sudo k3s kubectl apply -f -' < chains/cardano/k3s/pool-params-watcher.yaml
ssh main2 'sudo k3s kubectl apply -f -' < chains/cardano/k3s/bp-key-audit.yaml

# main1 — public relay TCP watcher (all nets)
ssh main1 'sudo k3s kubectl apply -f -' < chains/cardano/k3s/relay-offline-watcher.yaml
```

Pool-params state ConfigMaps need RBAC (apply with the CronJobs):

```bash
ssh main1 'sudo k3s kubectl apply -f -' < chains/cardano/k3s/pool-params-watcher-rbac.yaml
ssh main2 'sudo k3s kubectl apply -f -' < chains/cardano/k3s/pool-params-watcher-rbac.yaml
```

Without that Role, Discord may re-fire the same “active/pending” every hour.

## Discord (optional)

```bash
kubectl -n cardano-silem create secret generic pool-params-discord \
  --from-literal=webhook='https://discord.com/api/webhooks/...'
kubectl -n cardano-silem create secret generic bp-key-audit-discord \
  --from-literal=webhook='https://discord.com/api/webhooks/...'
```

Secrets are `optional: true` — missing webhook does not break the Job.

## Manual one-shot (no wait for Cron)

```bash
kubectl -n cardano-silem create job --from=cronjob/cardano-silem-pool-params-watch silem-pp-now
kubectl -n cardano-silem logs -f job/silem-pp-now
```
