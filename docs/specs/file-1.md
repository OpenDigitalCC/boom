---
title: "file-1: a file parameter type, bytes to an operation without a path on the host"
subtitle: "From inbox/2026-10-18-lazysite-a-file-parameter-type.md (lazysite SM1162, the lab's receipt photo)"
brand: plain
---

Read first:
- the filing;
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `docs/specs/runs-6.md` (blobs);
- `lib/Odoo/Ops/Operation.pm` (types);
- `lib/Odoo/Ops/Blob.pm`;
- `lib/Odoo/Ops/Core/Attach.pm`, `CRM/Attach.pm` (if present), `Discuss/Post.pm`;
- `lib/Odoo/Ops/Service.pm` and `Client/Daemon.pm` (the daemon's wire).

# The type

A parameter declared `{ type => 'file', max_bytes => N, required => ... }`.

- **In the library and the daemon client,** the value is `{ name => 'receipt.jpg', bytes => $raw, mimetype => 'image/jpeg' }`. `mimetype` is optional; when absent, OOM sniffs it from magic bytes for the common types (JPEG, PNG, GIF, WebP, PDF), else `application/octet-stream`.
- **On the daemon wire,** the bytes travel base64 in the request (`{"name","base64","mimetype"}`). The daemon decodes them before the operation sees them. They are never in a log.
- **On the command line,** a file parameter takes `--file name=PATH`. That is the operator's own file. A `--set` value is refused for a file parameter.
- **Checks:**
  - `bytes` is present and not over the parameter's `max_bytes` (refused `refused/too-large`, naming the size and the cap);
  - `name` is a plain file name (no slash, no NUL, at most 255 bytes).
- **In the plan,** the parameter shows `{name, bytes: N, sha256, mimetype}` only. The bytes go once to the run's blob store (`blobs/<sha256>`, runs-6) and are checked by digest at apply. They never appear in `plan.json`, the journal, `run.json`, the audit, `--json` output or an error.

# Operations that take it

- **`core.attach`:** `file` in place of `path`. Exactly one of the two is given. The attachment's `name` is the file's name unless `name` is given. `datas` comes from the blob at apply.
- **`discuss.post`:** `files`, a list of file values (at most 10), in place of attachment paths.
- **The CRM pack's attach,** if it has one, likewise.
- **`core.make` and `core.set`:** a binary field takes a file value (`set.<field>` of type file in the library; on the CLI, `--file set.<field>=PATH`). Today binary fields are refused there, so this closes runs-6's finding.

# Tests

- **Offline:**
  - the type's checks;
  - magic-byte sniffing;
  - the plan holding no bytes;
  - the blob checked at apply;
  - the daemon wire round trip;
  - each operation above;
  - nothing in the audit or output.
- **Live on 16, 18 and 19 and hr18:**
  - a 35 KB JPEG made in the test, through `core.attach` with `file` onto a stamped partner, read back byte for byte;
  - a `discuss.post` with one file;
  - `core.make` of a stamped record with a binary field.

  Remove them. Do not use `lzs16`.

# Documentation

- `docs/OPS.md`: "File parameters".
- `docs/AGENT-GUIDE.md`: no new line.
- `debian/changelog`: bullets under the open 0.34 entry.
- Rebuild the registry index if modules are added.
- State the behaviour as it stands.
