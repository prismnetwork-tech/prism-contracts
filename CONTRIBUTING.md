# Contributing

Contract changes can affect user funds and require narrow, evidence-backed pull
requests.

## Workflow

1. Open a design issue for settlement, authorization, economic or storage
   changes.
2. Branch from `main`.
3. Add unit, fuzz and invariant coverage.
4. Document compatibility and deployment impact.
5. Run `./scripts/validate.sh`.
6. Open a focused pull request.

All commits require a Developer Certificate of Origin sign-off:

```sh
git commit --signoff
```

Reviewers evaluate fund conservation, authorization, replay resistance,
reentrancy, pause behavior, boundary arithmetic and operational recovery.
