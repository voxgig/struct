# Patches awaiting a push with the `workflow` scope

A change under `.github/workflows/` can only be pushed by a credential
that holds GitHub's `workflow` scope. When a writing session does not
have that scope, the change travels here instead as a patch against
`main`, for a maintainer to apply and push.

Remove the patch in the same change that applies it, so this folder
holds only what is still pending. Left behind, it blocks the release
targets, which refuse to run with untracked or stale files present.

## Pending patches

### `c-leak-check.patch`

Adds a `Check for leaks` step to the `test-c` job of
`.github/workflows/build.yml`. On Linux it runs the C corpus under
AddressSanitizer with leak detection on:

```sh
cd c && ASAN_OPTIONS=detect_leaks=1 make sanitize
```

The macOS leg skips the step, because LeakSanitizer does not run there.

Why: the C corpus run leaked 2,737,200 bytes in 147,347 allocations
before the library fixes for issue 207 on this branch. With those fixes
the run is leak-free, so the step fails the job on any new leak rather
than letting one accumulate unseen again.

To check it before pushing, run the command above from the repository
root: it exits 0 with the library fixes, and non-zero on the commit before
them. `bin/apply-patches struct` in voxgig/admin applies it and removes
this folder. By hand, the same steps are:

```sh
git switch main && git pull --ff-only
git apply --check patch/c-leak-check.patch
git am < patch/c-leak-check.patch
git rm -rq patch
git commit --amend --no-edit
git push origin main
```

The `git rm` and the amend delete this folder, which holds nothing else,
and fold the deletion into the applied commit. Apply it after the
library fixes have landed on `main`, or the new step fails at once.
