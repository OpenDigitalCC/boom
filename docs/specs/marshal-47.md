---
title: "marshal-47: a method that answers nothing over XML-RPC is done, not failed"
subtitle: "Odoo commits a call and then cannot marshal its None answer; OOM reports the call as done with no answer, and the read-back proves it"
brand: plain
---

Read first: `docs/specs/README.md`; `lib/Odoo/Transport/XMLRPC.pm` (the fault decoding around lines 170-200); `lib/Odoo/Client.pm` `_call` (the retry ladder and the `write` mark); `lib/Odoo/Transport.pm` `is_read_method`; `lib/Odoo/Ops/Runner.pm` where it applies a `call` change and reads back (`verify`); `docs/MAPPER-SPEC.md` section 9, the `reconcile()` row (live 21 October: over XML-RPC `action_post` fails with `cannot marshal None unless allow_none is enabled`, so the reconcile operations were declared JSON-RPC only).

For the idea only: `/srv/projects/odoo/research/mcp-odoo/src/src/odoo_mcp/tools_write.py` lines 789-803, an external server reviewed on 18 November. It treats that fault as committed.

# Why

Odoo's XML-RPC endpoint runs the method in its own transaction, commits it, and only then serialises the answer. A method that returns `None` therefore makes its change, and then the endpoint fails with the fault above. Today OOM reports that call as failed. Three things follow:

- the Runner stops;
- the journal records a change as failed that Odoo made;
- a resume plans it again.

Check the commit order in the Odoo source for each series, `odoo/service/model.py` and `odoo/http.py` (OCB is cloned at `/srv/projects/odoo/OCB`: 16.0 and 18.0 locally; fetch nothing). Record the line numbers in the MAPPER-SPEC row. If the source shows a series where the answer is serialised inside the transaction, stop and report: the fix is wrong there.

# M-1: the transport says what happened

In `Odoo::Transport::XMLRPC`, a fault that meets both conditions below is not an error:

- its string is exactly Odoo's marshalling refusal of `None`; match `cannot marshal None unless allow_none is enabled`, anchored, and nothing broader;
- the service is `object` and the method is `execute_kw`.

The call returns `undef`, the answer JSON-RPC gives for the same method. The transport also marks the result as an unmarshalled answer, `answer => 'none-unmarshalled'`, in a way the Client can read without changing the return value for other callers. A side channel on the transport object, read once by the Client, is enough. Choose the least intrusive way and say which in the POD.

A read method (`is_read_method`) with that fault is still an error: a read that answers nothing is a bug in the call, not a commit.

# M-2: the Runner proves it

When a `call` change returns that mark, the Runner does three things:

- records it in the journal as `answered: none (over XML-RPC Odoo cannot marshal an empty answer; the call ran)`;
- relies on the change's `verify` read-back for proof, exactly as for any call;
- holds a change with no `verify` as `unverified`, with that reason, rather than reporting it as proven. Do not invent a read-back.

Find each operation whose call changes carry no `verify` and list them in the report. Don't add `verify` to them in this piece unless the read-back is obvious from the behaviour file.

The MAPPER-SPEC row changes from "JSON-RPC only" to what is now true, with the evidence grade. The operations that were declared JSON-RPC only for this reason (search `docs/` and `lib/` for the restriction) lose the restriction once the live test passes on that series.

# Tests and documentation

- **Offline `t/184-marshal47.t`:** use a fake XML-RPC server response, at the transport level, with a canned fault body. Cover:
  - the exact fault string on `execute_kw` of a write method, which returns undef with the mark;
  - the same fault on a read method, which is an error;
  - a fault with similar but different text, which is an error;
  - the fault on another service, which is an error;
  - the retry ladder never resending a call with the mark;
  - the Runner journalling `answered: none`, proving through `verify`, and holding a change with no `verify` as `unverified`;
  - JSON-RPC behaving as before.
- **Live `t/185-marshal47-live.t`:** gated, on 16 and 18, with the ops config's transport overridden to XML-RPC. A config with `transport = xmlrpc` written by the test to a 0600 file in a temporary directory is fine; never edit the shared configs.
  - Make a stamped draft customer invoice and post it with `core.action` `action_post` over XML-RPC.
  - Prove the run ends applied, that the journal says `answered: none`, and that the read-back shows `state = posted`.
  - Then prove the same post of a second invoice over JSON-RPC behaves as before.

  Record both in `docs/TEST-RESULTS.md`, and the commit-order source lines in `docs/MAPPER-SPEC.md`.
- **Docs:**
  - `docs/OPS.md`: one paragraph, where transports are described;
  - the POD of `Odoo::Transport::XMLRPC`;
  - `debian/changelog`: bullets under the open 0.47 entry.

Out of scope: `allow_none` on the client side (Odoo's server refuses, not ours); other XML-RPC faults.
