# Patches awaiting a push with the `workflow` scope

A change under `.github/workflows/` can only be pushed by a credential
that holds GitHub's `workflow` scope. When a writing session does not
have that scope, the change travels here instead as a patch against
`main`, for a maintainer to apply and push.

Remove the patch in the same change that applies it, so this folder
holds only what is still pending.

## Pending patches

### `macos-only-nightly.patch`

Lets a manual dispatch run the macOS legs. `main` already runs them only on
the nightly schedule, at 01:41 UTC, so a push, a pull request or a dispatch
never reaches them. The patch gives the `Build and Test` workflow,
`.github/workflows/build.yml`, a boolean `macos` input, and every job's
macOS exclude honours it:

```sh
gh workflow run build.yml --ref main -f macos=true
```

It also corrects the one sentence of the schedule's comment that the input
makes untrue, keeping the rest of that comment, and the macOS paragraph in
`AGENTS.md`. `lint.yml` names macOS only inside an install script that runs
on ubuntu, so it is unchanged.

Every voxgig repository shares one small pool of GitHub-hosted macOS
runners, about four jobs at a time, and each of them now runs macOS only on
its nightly schedule, or on a dispatch that sets `macos`.

Apply it with:

```sh
git switch main && git pull --ff-only
git am patch/macos-only-nightly.patch
git rm -rq patch
git commit --amend --no-edit
git push origin main
```

The `git rm` and the amend delete this folder, which holds nothing else,
and fold the deletion into the applied commit. A `patch/` folder left on
`main` is a bug.
