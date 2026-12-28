# Changelog

## Unreleased

- Read an IO object given to `Mbox.each` piece by piece instead of loading the whole mailbox. Going through 183 MB takes 44 MB of memory instead of 225 MB.
- Read escaped parentheses in an address comment. `jane@x.test (a \) b)` gave the address `jane@x.test  b)`.

## 0.1.2 — 2026-12-28

- Read the parts of a `multipart/digest` as messages when they have no content type of their own.
- Show the text of a multipart message that has no parts. Its body was dropped.
- Find the body when the empty line after the header, or the whole header, is missing.
- Read the sender of a bounce, `MAILER-DAEMON <>`, as a name with an empty address. The name was used as the address.

## 0.1.1 — 2026-12-24

- Add `Message#text`, the plain-text body with `format=flowed` lines joined.
- Add `Part#message`, which parses a forwarded `message/rfc822` part.
- Recover the parts of a multipart message whose boundary parameter is missing or wrong.
- Decode raw UTF-8 headers, language tags, characters split across encoded words, and encoded file names.
- Treat charset labels as mail clients do, and never raise for one that Ruby cannot convert.
- Split addresses before decoding their names, and read names from trailing comments.
- Keep parts without headers, line endings in binary parts, and RFC 2231 names that also have a plain fallback.
- `text_part` and `html_part` no longer return a part marked as an attachment.
- `date` returns nil for a value without a year instead of filling in the current date.
- Unescape `>From ` lines in mbox files, and ignore a Content-Length that does not end at a message.
- Keep messages without a Message-ID, and reference cycles, when building threads.
- Limit multipart nesting to 64 levels.
- Decode base64 bodies and split mbox files in linear time.

## 0.1.0 — 2026-09-21

- Initial release.
