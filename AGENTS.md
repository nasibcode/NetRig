# Agent instructions

This repository is the NetRig Swift 6 networking SDK (`NetRig`, `NetRigMock`) and the iOS sample (`SampleApp`).

At the start of a non-trivial task, read [docs/dump/README.md](docs/dump/README.md) so you know the current stack and what was already tried.

When adding or changing an API:

1. Follow [`.cursor/skills/netrig-mock/SKILL.md`](.cursor/skills/netrig-mock/SKILL.md).
2. Match `Endpoint.id` to fixture `endpointID`. Enable mocks by swapping `Transport` to `MockTransport`.
3. Reuse `Fixtures/_shared` with `$ref` and `$envelope`. Author JSON only in repo `Fixtures/`. Update `Catalog/endpoints.json`.
4. Read [docs/DEVELOPER.md](docs/DEVELOPER.md) for how the stack works.
5. If you try an approach that is rejected or replaced, add an entry under [docs/dump/](docs/dump/README.md).
