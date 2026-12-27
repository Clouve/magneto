# Testing the AI Studio image

What the image is: `CLAUDE.md`, "AI Studio", and the headers of `apps/ai-studio/docker-compose.yml` and
`apps/ai-studio/image/Dockerfile`.

```bash
bash tests/ai-studio-page.test.sh [--static | --image <ref>]    # port 80 shows the fixed page, never the Vite dev server. --static needs no Docker
bash tests/ai-studio-seed.test.sh                               # the seeded starter's page, text and lock files. python3, no Docker
```

`ssh-host-keys.test.sh` and `new-disk-start.test.sh` take `ai-studio` too.

## Rules for the seed project (`apps/ai-studio/image/seed/`)

- Its page names only ways into MongoDB that work: mongo-express, or the AI Assistant running `mongosh`. No seed file offers a
  tunnel, port forwarding or `ssh -L`/`-R`.
- `backend/` and `frontend/` each have a `package-lock.json` that `npm ci` takes, and the Dockerfile installs both with `npm ci`, so
  the starter's packages are the same in every build. Every package comes from registry.npmjs.org, each package with a native
  binding for linux x64 has its arm64 one too, and each glibc or musl binding records its libc, so `npm ci` on Ubuntu skips the
  musl ones.
- After a change to a seed `package.json`, write its lock again from nothing with npm 11. npm 10 and older write no libc, and
  npm 11 adds none to the entries an old lock already has. In that folder:

  ```bash
  rm package-lock.json && npx -y npm@11 install --package-lock-only && npm audit
  ```
