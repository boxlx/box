# Releasing box

Installs and `box update` follow the **latest GitHub release**, never `main`.
So `main` can move freely, and users only get what was tagged.

## Cut a release

1. Bump `VERSION` (e.g. `0.2.0`) in a PR and merge it once CI is green.
2. Tag that commit and push the tag:

   ```bash
   git tag v0.2.0 && git push origin v0.2.0
   ```

3. `.github/workflows/release.yml` then checks the tag matches `VERSION`,
   runs the full CI (shellcheck, smoke tests, VM tests), and publishes the
   release with three files:
   - `box.tar.gz`: every tracked file under `box/`, minus `test/` and `.github/`
   - `install.sh`: the installer, so `releases/latest/download/install.sh` works
   - `SHA256SUMS`: `install.sh` and `box update` refuse a `box.tar.gz` that doesn't match

   Each file also gets signed build provenance (GitHub artifact attestations),
   which anyone can check with `gh attestation verify <file> --repo boxlx/box`.

To build the same files locally: `scripts/release.sh dist`. Both test scripts
install from a release built this way, through its own `install.sh`.

## The short install URL

`https://box.ommishra.in/install.sh` should redirect (302/307) to
`https://github.com/boxlx/box/releases/latest/download/install.sh`. `curl -L`
follows it, so the site never serves an old copy and needs no change per
release. On Vercel, for example, in `vercel.json`:

```json
{
  "redirects": [
    {
      "source": "/install.sh",
      "destination": "https://github.com/boxlx/box/releases/latest/download/install.sh",
      "permanent": false
    }
  ]
}
```

## Development installs

`--ref main` (or `BOX_REF=main`) installs a git checkout instead of a release.
`box update` then pulls that branch, and `box version` ends in `-dev`.
