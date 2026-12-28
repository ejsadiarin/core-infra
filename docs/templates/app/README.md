# Deploy an app: the template

Flux doesn't read this folder, so nothing here runs. Copy it into `apps/`, change
the marked values, push, and Flux deploys it. Everything is done on `orion`.
[`aurelith`](#example-aurelith) is worked out at the end.

| File | Use it |
|---|---|
| [`app.yaml`](app.yaml) | Always. Namespace, Deployment, Service, HTTPRoute, with a comment on every value to change |
| [`kustomization.yaml`](kustomization.yaml) | Always. The list of files |
| [`optional/image.yml`](optional/image.yml) | You build the image yourself. Goes into the app's own repository |
| [`optional/volume.yaml`](optional/volume.yaml) | The app keeps data |
| [`optional/secret.example.yaml`](optional/secret.example.yaml) | The app needs a password or token |

A small real one to compare with: [`apps/bentopdf`](../../../apps/bentopdf/bentopdf.yaml).

## Steps

**1. Copy it and set the name.** Lowercase letters, digits and `-` only:

```sh
cd ~/personal/core-infra && git pull
NAME=aurelith                                    # CHANGE
mkdir apps/$NAME && cp docs/templates/app/{app,kustomization}.yaml apps/$NAME/
sed -i "s/my-app/$NAME/g" apps/$NAME/*.yaml
grep -n CHANGE apps/$NAME/*.yaml                 # your to-do list
```

**2. Change the marked values.** Open `apps/<name>/app.yaml` and go through the list.

**3. Turn it on:** add `  - <name>` at the end of `apps/kustomization.yaml`. Without
it, Flux ignores the folder.

**4. Test.** Nothing goes live yet:

```sh
export KUBECONFIG=~/.kube/homelab.yaml
flux build kustomization apps --path ./apps --kustomization-file ./clusters/homelab/apps.yaml --dry-run >/dev/null && echo BUILD OK
kubectl apply --dry-run=client -k apps/$NAME     # one "created (dry run)" line per object
```

**5. Push.** This deploys it:

```sh
git add apps/$NAME apps/kustomization.yaml
git commit -m "feat($NAME): run it on the cluster" && git push
```

**6. Check**, after a minute or two:

```sh
flux get kustomization apps                      # your commit, Ready True
kubectl -n $NAME get pods                        # 1/1 Running
curl -sI https://$NAME.lab.ejsadiarin.com | head -1   # 200
```

DNS, the certificate and HTTPS need nothing: every `*.lab` name has them already.
The address works on the tailnet only.

**Later:** a new version is a new tag in `app.yaml`, then commit and push. To undo,
`git revert <commit>` and push. Taking the line out of `apps/kustomization.yaml`
removes the app, **and its volume with the data**.

## Which values?

If it runs in Docker now, ask Docker:

```sh
docker inspect <container> --format 'user={{.Config.User}} ports={{json .Config.ExposedPorts}} mounts={{json .Mounts}}'
```

| In Compose | In `app.yaml` |
|---|---|
| `image:` | `image`, with an exact tag |
| `ports: "4180:80"` | The number on the **right** (80): `containerPort`, both probes, `targetPort`. The left one is gone: the address replaces it |
| `environment:` | `env`; passwords go in a Secret |
| `volumes:` | `volume.yaml`, plus the `data` lines |
| `restart:` | Nothing: a Deployment always restarts |
| `user:`, or the image's user | `runAsUser`. Empty or `root`: try `1000`; nginx images: `101` |

## If the app needs a secret

```sh
cp docs/templates/app/optional/secret.example.yaml apps/$NAME/secret.sops.yaml
sed -i "s/my-app/$NAME/g" apps/$NAME/secret.sops.yaml
sops -e -i apps/$NAME/secret.sops.yaml           # encrypt the example first
sops apps/$NAME/secret.sops.yaml                 # now put the real values in; saving encrypts them
```

Then remove the `# ` before `secret.sops.yaml` in `kustomization.yaml` and before the
`envFrom` lines in `app.yaml`.

## When it doesn't start

`kubectl -n <name> describe pod` (the last lines) and `kubectl -n <name> logs deploy/<name>`.

| You see | It means |
|---|---|
| `ImagePullBackOff` | Wrong image or tag, or the package on GitHub is still private |
| `CreateContainerConfigError` | A Secret it asks for doesn't exist, or `runAsUser` is missing |
| `Read-only file system` | The app writes there: give that path an `emptyDir`, like `/tmp` |
| `Permission denied` | Wrong `runAsUser`, or a volume without `fsGroup` |
| `0/1 Running` for long | The probe gets no 200: check its path and port |
| `OOMKilled` | Raise the memory limit |
| The browser says 404 | The host name in the HTTPRoute, or the app isn't in `apps/kustomization.yaml` |
| The browser says 503 | No pod is ready: look at the pod |

## Example: aurelith

It runs in Docker on `homelab`, port 4180, and keeps nothing on the server. Its
image ran locked down like this in Podman on 2026-12-28, and the filled-in template
ran on the drill cluster with the plain nginx image that aurelith is built on.

**1. Publish the image.** It exists only on `homelab`; the cluster needs it from a registry.

- Copy `optional/image.yml` to `.github/workflows/image.yml` in the aurelith
  repository, and remove the `# ` before the two `build-args` lines: `/version.json`
  shows that commit. Commit and push.
- When the run on GitHub's **Actions** page is green, open the package on your
  GitHub profile, **Packages → aurelith**. Copy its `sha-…` tag. If it says
  *Private*: **Package settings → Change visibility → Public**. Then anyone can
  download the image; the repository is public already.

**2. The values**, after step 1 of [Steps](#steps) with `NAME=aurelith`:

| Line in `app.yaml` | Value |
|---|---|
| `runAsUser`, `runAsGroup` | `101` |
| `image` | `ghcr.io/ejsadiarin/aurelith:sha-…` |
| `containerPort`, both probes' `port`, `targetPort` | `80` |
| `cache` and `run`: two lines under `volumeMounts`, two under `volumes` | Remove the `# ` (nginx) |
| Memory, `hostnames` | Leave them |

**3. Go on with steps 3 to 6.**

**4. Bring your saves.** The game keeps them in the browser, and a browser keeps them
per address, so the new address starts empty. In each browser you play in, press
F12 → **Console**:

```js
// at the OLD address: copies the saves to the clipboard
copy(JSON.stringify(localStorage))
```

```js
// at the NEW address: paste them between the backticks, then reload. Replaces what is saved there
Object.entries(JSON.parse(String.raw`PASTE HERE`)).forEach(([k, v]) => localStorage.setItem(k, v))
```

**5. Only then stop the old one:** `ssh homelab 'cd ~/personal/aurelith && docker compose stop'`.

Two things change:

- **Only tailnet devices reach it.** Someone who plays over the home network without
  Tailscale loses it.
- **`scripts/deploy-release.sh` in aurelith still deploys to Docker on `homelab`**, and
  would start the old one again. A release is now: push, wait for the image, put its
  tag in `apps/aurelith/app.yaml`, push. Change that script and its docs too.
