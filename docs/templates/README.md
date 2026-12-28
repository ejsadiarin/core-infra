# Templates

**To deploy a new app, use [`app/`](app/README.md).** The rest of this page is about
CORE manifests that are not applied yet.

Flux doesn't read this folder. To use one of these, copy it into
`apps/coregateway/`, adjust it, and add it to that folder's
`kustomization.yaml`. The [build guide](../homelab-k3s.md) is the source of
truth for the cluster.

| File | What it is | State |
|---|---|---|
| `sops-rotation-cronjob.yaml` | Jobs that rotate the gateway's signing key through pull requests | Not applied: the steps below, once the platform has been stable for a few weeks |
| `examples/sops-rotation-image.Dockerfile` | The image for those jobs | Not built |
| `examples/sops-gateway-jwt-keys-secret.yaml` | Shape of the signing key's Secret | In use, encrypted: `apps/coregateway/gateway-jwt-keys.sops.yaml` |
| `examples/sops-dot-sops.yaml` | The `.sops.yaml` creation rule | In use: `/.sops.yaml` (build guide section 7) |
| `examples/sops-age-secret.yaml` | Shape of the `sops-age` Secret | In use: created with `kubectl`, never committed |
| `examples/sops-flux-kustomization.yaml` | The `decryption` stanza | In use: `clusters/homelab/apps.yaml` (build guide 8.3) |

The gateway's key mount, the vault worker and the network policies had
templates too. The real files, with their notes, are in `apps/coregateway/`.

Don't go on until a check passes.

## Rotation jobs

sops encrypts at rest; it does not generate or rotate anything. The rotation
CronJobs do that and propose each phase as a **pull request** you merge. Flux
decrypts and applies; Reloader rolls the gateway.

- [ ] Build the job image (`examples/sops-rotation-image.Dockerfile`), push it
      to `ghcr.io/ejsadiarin/jwt-rotation`, and pin it by digest in
      `sops-rotation-cronjob.yaml`
- [ ] Copy the cluster age key into the app namespace. The jobs decrypt the
      Secret themselves and cannot mount `flux-system`'s copy. Take
      `cluster.agekey` from Vaultwarden (build guide section 7), then:
      `kubectl -n coregateway create secret generic sops-age --from-file=age.agekey=cluster.agekey && shred -u cluster.agekey`
- [ ] Create Secret `jwt-rotation-git` in `coregateway` with key `token`: a
      fine-grained token on `core-infra` only, `contents:write` +
      `pull-requests:write`. Encrypt it as `apps/coregateway/jwt-rotation-git.sops.yaml`
- [ ] Check the env values in `sops-rotation-cronjob.yaml` (`GITOPS_REPO`,
      `SECRET_FILE`, `JWKS_URL`) match `core-infra`
- [ ] Commit `sops-rotation-cronjob.yaml` under `apps/coregateway/` (quarterly
      `sops-jwt-rotation`, 15-minute `sops-jwt-rotation-retire`, suspended
      manual variant)
- [ ] Dry-run phase 1:
      `kubectl create job --from=cronjob/sops-jwt-rotation-manual test-rotation -n coregateway`
      → a PR appears with `kid` moved to `prev_kid`, `rotated-at` set, and
      ciphertext only
- [ ] Merge it, let Flux reconcile, confirm JWKS lists **both** kids, then
      wait for the retire PR (within 15 minutes after the 1200s drain) and
      merge that
- [ ] Confirm the old key is gone from JWKS and the Secret's `prev_*` are
      empty; delete the test Job

Full policy, manual commands and failure modes:
[`docs/runbooks/jwt-key-rotation.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/runbooks/jwt-key-rotation.md).

Then: rotation is checked quarterly against a 90-day policy. You merge two
pull requests per rotation; the rest is automatic. How the tokens work:
[`auth-flow.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/auth-flow.md).
