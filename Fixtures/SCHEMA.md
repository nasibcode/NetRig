# Fixture schema

A fixture is a JSON object:

- `endpointID` (string, required) — matches `Endpoint.id`
- `match.method` / `match.path` (optional) — used if id is missing
- `status` (int, default 200)
- `headers` (object)
- `delay` (milliseconds)
- `body` — JSON value, or `null`
- `bodyFile` — relative path instead of `body`

Composition keys inside `body`:

- `"$ref": "_shared/user.json"` — load that object, then merge sibling keys on top
- `"$envelope": "_shared/envelope.json"` — start from that object, then merge the rest (usually `data`)

`FixtureStore` resolves these before the app or tests decode. Author files only in repo `Fixtures/`. Tests and the sample copy that tree; do not duplicate JSON.
