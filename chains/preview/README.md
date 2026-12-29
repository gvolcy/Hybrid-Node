# Cardano Preview

The Preview network uses a dedicated image for the Dijkstra hard fork:

```text
ghcr.io/gvolcy/hybrid-node:preview-12.0.1
```

Build it with GitHub Actions **Build**, selecting `chain=preview`. Version pins
are in `versions.env`. Mainnet and Preprod continue to use the stable image
defined by `chains/cardano/versions.env`.

The image bundles the official Preview configuration and genesis files,
including `dijkstra-genesis.json`. At startup it replaces incompatible saved
or pinned configurations, saves the previous configuration as
`config.json.pre-node12`, and preserves the existing topology.

Cardano node 12 cannot use ledger snapshots from node 11. On its first start,
this image downloads a verified Mithril snapshot from `pre-release-preview`.
The previous database is retained inside the database volume at
`.preview12-previous/`; remove it only after verifying the upgraded node.
At least 25 GiB of free space is required for this restore. If the download
fails or space is insufficient, the node keeps its existing database and
replays the chain. Set `PREVIEW_MITHRIL_RESTORE=N` to skip the restore.

## Deployment

1. Upgrade one relay first and verify that it reaches the current Preview tip
   in the Dijkstra era. Then upgrade the remaining relays.
2. Remove any mounted override of `/usr/local/bin/entrypoint.sh` so the image's
   entrypoint runs.
3. Allow at least 24 hours in the startup probe for downloading or replaying.
4. Upgrade block producers one at a time, away from leader slots.
5. If a node runs Mithril from a persistent volume, update that binary and any
   autostart script that pins its version to Mithril `2652.0-preview`. Otherwise,
   the autostart script can reinstall the previous signer.

To roll back, stop the node, restore both the previous database and the previous
configuration, and deploy the previous image.
