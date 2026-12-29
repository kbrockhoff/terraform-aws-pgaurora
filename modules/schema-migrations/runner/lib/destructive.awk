# Static scan of one migration file (specs/003-schema-migrations plan.md "Destructive gate").
#
# Usage: awk -v file=<name> -f destructive.awk <path>
#
# Removes -- comments, /* */ blocks, quoted strings and dollar-quoted bodies, splits what is left into
# statements, and prints one tab-separated line per finding:
#   D  file  line  pattern   destructive statement
#   M  file  line  reason    -- pgaurora:allow-destructive <reason> marker
#   T  file  line  keyword   transaction control (refused in every mode)
#   X  file  line  -         psql meta-command (refused in every mode)
#   N  file  line  keyword   statement that cannot run in a transaction block
# "line" is the line where the statement starts.

{
  raw[NR] = $0
  # Markers and meta-commands are checked on the raw lines
  if (match($0, /--[ \t]*pgaurora:allow-destructive[ \t]+[^ \t].*$/)) {
    m = substr($0, RSTART, RLENGTH)
    sub(/^--[ \t]*pgaurora:allow-destructive[ \t]+/, "", m)
    print "M\t" file "\t" NR "\t" m
  }
  if ($0 ~ /^[ \t]*\\/) {
    print "X\t" file "\t" NR "\t-"
  }
  text = text $0 "\n"
}

END {
  n = length(text)
  state = "code"   # code | line_comment | block_comment | squote | dquote | dollar
  depth = 0
  tag = ""
  line = 1
  stmt = ""
  stmt_line = 0
  i = 1
  while (i <= n) {
    c = substr(text, i, 1)
    c2 = substr(text, i, 2)
    if (state == "code") {
      if (c2 == "--") { state = "line_comment"; i += 2; continue }
      if (c2 == "/*") { state = "block_comment"; depth = 1; i += 2; continue }
      if (c == "'") { state = "squote"; stmt = stmt " "; i++; continue }
      if (c == "\"") { state = "dquote"; stmt = stmt "\"q\""; i++; continue }
      if (c == "$") {
        rest = substr(text, i)
        if (match(rest, /^\$[A-Za-z_]*\$/)) {
          tag = substr(rest, 1, RLENGTH)
          state = "dollar"
          stmt = stmt " $body$ "
          i += RLENGTH
          continue
        }
      }
      if (c == ";") {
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
    if (c == "\n") { line++ }
    if (state == "line_comment") {
      if (c == "\n") {
        state = "code"
        stmt = stmt " "
      }
      i++
      continue
    }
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
  finish(stmt, stmt_line)
}

function finish(s, at,    u) {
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

  if (u ~ /^DROP (TABLE|SCHEMA|VIEW|MATERIALIZED VIEW|SEQUENCE|TYPE|DOMAIN|FUNCTION|PROCEDURE|INDEX|TRIGGER|POLICY|EXTENSION|RULE|AGGREGATE|OWNED)( |$)/) {
    split(u, w, " ")
    p = "DROP " w[2]
    if (w[2] == "MATERIALIZED") { p = "DROP MATERIALIZED VIEW" }
    print "D\t" file "\t" at "\t" p
  } else if (u ~ /^TRUNCATE( |$)/) {
    print "D\t" file "\t" at "\tTRUNCATE"
  } else if (u ~ /^ALTER TABLE .* DROP( |$)/) {
    print "D\t" file "\t" at "\tALTER TABLE ... DROP"
  } else if (u ~ /^DELETE FROM / && u !~ / WHERE /) {
    print "D\t" file "\t" at "\tDELETE without WHERE"
  }

  if (u ~ /(^| )CONCURRENTLY( |$)/) {
    print "N\t" file "\t" at "\tCONCURRENTLY"
  } else if (u ~ /^(VACUUM|CREATE DATABASE|DROP DATABASE|ALTER SYSTEM|CREATE TABLESPACE)( |$)/) {
    split(u, w, " ")
    print "N\t" file "\t" at "\t" w[1]
  }
}
