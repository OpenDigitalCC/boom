---
title: "discuss-2: the Discuss pack on Odoo 18 and 19"
subtitle: "The later piece discuss-1 named: the same five operations on the series where the models are renamed (discuss.channel)"
brand: plain
---

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `docs/specs/discuss-1.md`;
- the Discuss pack and its tests;
- the `docs/MAPPER-SPEC.md` rows discuss-1 wrote for 16.

# What to do

1. **Survey 18 and 19,** as discuss-1 surveyed 16, and write each answer into `docs/MAPPER-SPEC.md` section 9 with evidence:
   - the models (`discuss.channel`, `discuss.channel.member`);
   - how posting and replying work;
   - how "seen" is held, and which public path or route moves it;
   - the route Odoo's own client uses to delete;
   - who may delete;
   - mentions and attachments.

   Read the source with `./scripts/cluster.sh src 18|19 <path>`.
2. **Map the names per series** through the pack's profile, so the five operations (`discuss.channels`, `discuss.messages`, `discuss.post`, `discuss.seen`, `discuss.delete`) run unchanged on 18 and 19. Where Odoo's path differs (a route renamed, a parameter changed), the operation follows Odoo's own client on that series. Lift the `refused/series` refusal for 18 and 19. 17 stays refused as not probed.
3. **Live on 18, 19 and hr18,** as discuss-1's live test does on 16: stamped users and channel, post, reply, read as the other user, seen, delete, removal. Use demo18, demo19 and hr18. Do not use lzs16.

# Documentation

- `docs/OPS.md`: the Discuss section names the series it serves.
- `debian/changelog`: bullets under the open 0.33 entry.
- No guide line.
- State the behaviour as it stands.
