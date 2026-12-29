# Server error text for results, summaries and logs (FR-017: no row data). Keeps the message's words,
# identifiers ("relation \"orders\""), SQLSTATE and position; replaces literal values:
#   'text'            -> '<redacted>'
#   Key (id)=(42)     -> Key (id)=(<redacted>)
# Flyway's multi-line report is reduced to its "Message :" line, which drops the "Statement :" SQL text.
# Messages a migration builds itself (RAISE EXCEPTION '...%', value) cannot be told apart from server
# text; do not put row data in them.
def redact:
  gsub("'(?:[^']|'')*'"; "'<redacted>'")
  | gsub("\\((?<k>[^()]*)\\)=\\([^()]*\\)"; "(\(.k))=(<redacted>)");

def server_message:
  (split("\n") | map(select(test("\\S")))) as $l
  | (($l | map(select(test("^Message *:"))) | first) // $l[0] // "")
  | sub("^Message *: *"; "")
  | redact;
