---
title: "mail-39: preview and test show the plain-text part as a recipient gets it"
subtitle: "From inbox/2026-10-20-plain-text-unsubscribe-link-does-not-unsubscribe.md (Xi marketing); owner, 2026-10-20"
brand: plain
---

Read first: the filing; `docs/PURPOSE.md`; `docs/specs/README.md`; `docs/specs/mail-38.md`; the mailing pack (`mailing.preview`, `mailing.test`, the create note about the unsubscribe anchor); `/srv/projects/odoo/oca/module-fixes/odoo/001-mass-mailing-text-part-unsubscribe-404.md` (the Odoo fault, with source lines for 16 and 18).

# The fact

On 16 and 18, Odoo makes a mailing mail's plain-text part (`html2plaintext` of the body) before `mass_mailing` swaps the recipient's unsubscribe and view links into the HTML part. So the text part keeps `<base_url>/unsubscribe_from_list`, a dummy route that answers 404. Each mail also carries a per-recipient `List-Unsubscribe` one-click header, and that works. OOM cannot make the per-recipient link itself: it is signed with the database secret, which OOM never reads.

# M-1: preview shows the text part

- `mailing.preview` adds `text`: the plain-text part as Odoo will derive it.
- On 16, take the rendered body Odoo returns and apply Odoo's own `html2plaintext` rules. Reproduce them faithfully in Perl and test them against Odoo's output for a fixture body: links become `text [n]` with the URL listed after, `<br>` and `<p>` become newlines. Do not guess.
- On 18, where `rendered_by: none`, render the stored `body_html` the same way and say it is unpersonalised.
- It also adds `text_links`: each link of the text part with a verdict. `unsubscribe-placeholder` means it will answer 404, citing the fault. `view-placeholder` means the same for the view link. Anything else is `ok`.
- When a placeholder remains, the plan of `mailing.send` and the mailshot tool's `prepare` carry one line: the text part's unsubscribe link will 404, the HTML part and the `List-Unsubscribe` header work, see the fault. It is a warning, never a refusal: the send is the caller's decision.

# M-2: test reads the sent mail back

- `mailing.test` reads the test mail back from a mail catcher, named by the config key `mailcatcher` (a Mailpit URL), when one is set.
- It reports both parts, the `List-Unsubscribe` and `List-Unsubscribe-Post` headers, and the same `text_links` verdicts.
- Without a catcher, it says the read-back was not made. Odoo's test mail keeps the generic unsubscribe link even in HTML; mail-38 found this on 18. Say so in the answer, so a test mail is not mistaken for a recipient's.
- Live on demo16 and demo18, through the cluster's catcher: the text part holds the placeholder, the header holds the recipient's one-click URL, and a GET of the header's URL page answers 200. Do not POST to unsubscribe a real contact; use a stamped one.

# Tests and documentation

- Offline: the `html2plaintext` port against fixtures, verdicts, the plan line.
- Live: as above, on 16 and 18, removing what is made.
- `docs/OPS.md` (preview, test), `docs/use-cases/mailshot.md` (checking a send), `debian/changelog` under the open 0.39 entry.
