# Static scan of one migration file (specs/003-schema-migrations plan.md "Destructive gate").
#
# Usage: awk -v file=<name> -f destructive.awk <path>
#
# A small lexer removes -- comments, /* */ blocks (nested), quoted strings (including E'' escape
# strings), quoted identifiers and dollar-quoted bodies, splits what is left into statements (keeping
# SQL-standard BEGIN ATOMIC ... END bodies together), and prints one tab-separated line per finding:
#   D  file  line  pattern   destructive statement
#   M  file  line  reason    -- pgaurora:allow-destructive <reason> marker (in a comment only)
#   T  file  line  keyword   transaction control (refused in every mode)
#   X  file  line  -         psql meta-command: a backslash outside strings, comments and bodies
#                            (refused in every mode; psql would run it during validate)
#   N  file  line  keyword   statement that cannot run in a transaction block
# "line" is the line where the statement starts.

{ text = text $0 "\n" }

END {
  n = length(text)
  state = "code"   # code | line_comment | block_comment | squote | estring | dquote | dollar
  depth = 0
  tag = ""
  line = 1
  stmt = ""
  stmt_line = 0
  comment = ""
  comment_line = 0
  last_x = 0
  i = 1
  while (i <= n) {
    c = substr(text, i, 1)
    c2 = substr(text, i, 2)
    if (state == "code") {
      if (c2 == "--") { state = "line_comment"; comment = ""; comment_line = line; i += 2; continue }
      if (c2 == "/*") { state = "block_comment"; depth = 1; i += 2; continue }
      if (c == "'") {
        # E'...' (or e'...') escape string: E is a separate token, not the end of an identifier
        p = substr(text, i - 1, 1)
        pp = (i > 2) ? substr(text, i - 2, 1) : " "
        if ((p == "E" || p == "e") && pp !~ /[A-Za-z0-9_$]/) { state = "estring" } else { state = "squote" }
        stmt = stmt " 's' "
        i++
        continue
      }
      if (c == "\"") { state = "dquote"; stmt = stmt " \"q\" "; i++; continue }
      if (c == "$") {
        rest = substr(text, i)
        if (match(rest, /^\$([A-Za-z_][A-Za-z0-9_]*)?\$/)) {
          tag = substr(rest, 1, RLENGTH)
          state = "dollar"
          stmt = stmt " $body$ "
          i += RLENGTH
          continue
        }
      }
      if (c == "\\") {
        if (last_x != line) { print "X\t" file "\t" line "\t-"; last_x = line }
        i++
        continue
      }
      if (c == ";") {
        if (atomic_open(stmt)) { stmt = stmt " ; "; i++; continue }
        finish(stmt, stmt_line)
        stmt = ""
        stmt_line = 0
        i++
        continue
      }
      if (c == "\n") {
        line++
        stmt = stmt " "
        i++
        continue
      }
      if (stmt_line == 0 && c !~ /[ \t\r]/) { stmt_line = line }
      stmt = stmt c
      i++
      continue
    }
    if (state == "line_comment") {
      if (c == "\n") {
        marker(comment, comment_line)
        line++
        state = "code"
        stmt = stmt " "
      } else {
        comment = comment c
      }
      i++
      continue
    }
    if (c == "\n") { line++ }
    if (state == "block_comment") {
      if (c2 == "/*") { depth++; i += 2; continue }
      if (c2 == "*/") {
        depth--
        i += 2
        if (depth == 0) { state = "code"; stmt = stmt " " }
        continue
      }
      i++
      continue
    }
    if (state == "squote") {
      if (c2 == "''") { i += 2; continue }
      if (c == "'") { state = "code" }
      i++
      continue
    }
    if (state == "estring") {
      if (c == "\\") {
        if (substr(text, i + 1, 1) == "\n") { line++ }
        i += 2
        continue
      }
      if (c2 == "''") { i += 2; continue }
      if (c == "'") { state = "code" }
      i++
      continue
    }
    if (state == "dquote") {
      if (c2 == "\"\"") { i += 2; continue }
      if (c == "\"") { state = "code" }
      i++
      continue
    }
    if (state == "dollar") {
      if (substr(text, i, length(tag)) == tag) {
        state = "code"
        i += length(tag)
        continue
      }
      i++
      continue
    }
  }
  if (state == "line_comment") { marker(comment, comment_line) }
  finish(stmt, stmt_line)
}

# marker <comment text> <line>: a -- pgaurora:allow-destructive <reason> comment
function marker(t, at) {
  if (match(t, /^[ \t]*pgaurora:allow-destructive[ \t]+[^ \t]/)) {
    sub(/^[ \t]*pgaurora:allow-destructive[ \t]+/, "", t)
    sub(/[ \t\r]+$/, "", t)
    print "M\t" file "\t" at "\t" t
  }
}

# atomic_open <statement so far>: true inside a BEGIN ATOMIC ... END body, where ; does not end the
# statement. CASE ... END pairs inside the body are counted too.
function atomic_open(s,    u, w, k, nw, bal, seen) {
  u = toupper(s)
  if (u !~ /BEGIN[ \t\r\n]+ATOMIC/) { return 0 }
  gsub(/[^A-Z0-9_]+/, " ", u)
  nw = split(u, w, " ")
  bal = 0
  seen = 0
  for (k = 1; k <= nw; k++) {
    if (w[k] == "BEGIN" && w[k + 1] == "ATOMIC") { bal++; seen = 1; k++ }
    else if (seen && w[k] == "CASE") { bal++ }
    else if (seen && w[k] == "END") { bal-- }
  }
  return bal > 0
}

# strip_parens <upper-case statement>: remove nested parenthesized expressions, so that only the outer
# statement's own clauses remain
function strip_parens(u,    prev) {
  prev = ""
  while (u != prev) {
    prev = u
    gsub(/\([^()]*\)/, "()", u)
  }
  return u
}

function finish(s, at,    u, v, tail) {
  u = toupper(s)
  gsub(/[ \t\r\n]+/, " ", u)
  sub(/^ /, "", u)
  sub(/ $/, "", u)
  if (u == "") { return }

  # Transaction control at statement level (DO and function bodies were removed with the dollar quotes)
  if (u ~ /^(BEGIN|COMMIT|ROLLBACK|END|ABORT|SAVEPOINT|RELEASE|START TRANSACTION|PREPARE TRANSACTION)( |$)/) {
    split(u, w, " ")
    print "T\t" file "\t" at "\t" w[1]
  }

  v = strip_parens(u)
  if (u ~ /^DROP (TABLE|SCHEMA|VIEW|MATERIALIZED VIEW|SEQUENCE|TYPE|DOMAIN|FUNCTION|PROCEDURE|INDEX|TRIGGER|POLICY|EXTENSION|RULE|AGGREGATE|OWNED)( |$)/) {
    split(u, w, " ")
    p = "DROP " w[2]
    if (w[2] == "MATERIALIZED") { p = "DROP MATERIALIZED VIEW" }
    print "D\t" file "\t" at "\t" p
  } else if (u ~ /^TRUNCATE( |$)/) {
    print "D\t" file "\t" at "\tTRUNCATE"
  } else if (u ~ /^ALTER TABLE .* DROP( |$)/) {
    print "D\t" file "\t" at "\tALTER TABLE ... DROP"
  } else if (v ~ /^(WITH .* )?DELETE FROM /) {
    # The outer DELETE's own WHERE, not one inside a CTE or a USING subquery
    tail = v
    sub(/^.*DELETE FROM /, "", tail)
    if (tail !~ / WHERE([ (]|$)/) { print "D\t" file "\t" at "\tDELETE without WHERE" }
  }

  if (u ~ /(^| )CONCURRENTLY( |$)/) {
    print "N\t" file "\t" at "\tCONCURRENTLY"
  } else if (u ~ /^(VACUUM|CREATE DATABASE|DROP DATABASE|ALTER SYSTEM|CREATE TABLESPACE)( |$)/) {
    split(u, w, " ")
    print "N\t" file "\t" at "\t" w[1]
  }
}
