#!/usr/bin/env bash
# Minimal JSON reader for the user-level harness hooks.
#
# Sourced, not executed. Sed-based extraction is not an option here: prompt text
# routinely contains quotes, braces, and newlines, and a regex that mis-parses a
# prompt would make the hook fire on the wrong thing.
#
# jin <json> <dotted.path> -> value on stdout, empty when absent or unparseable.
# Empty rather than an error, so a machine with no JSON tool degrades to "say
# nothing" instead of "break every prompt".

jin() {
  local blob="$1" path="$2"
  if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$blob" | HK_P="$path" python3 -c '
import json,os,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
for k in os.environ["HK_P"].split("."):
    if isinstance(d,dict) and k in d: d=d[k]
    else: sys.exit(0)
if isinstance(d,bool): print("true" if d else "false")
elif isinstance(d,(list,tuple)): print(" ".join(str(x) for x in d))
elif d is not None: print(d)
' 2>/dev/null
  elif command -v node >/dev/null 2>&1; then
    printf '%s' "$blob" | HK_P="$path" node -e '
let s="";process.stdin.on("data",c=>s+=c).on("end",()=>{
  let d;try{d=JSON.parse(s)}catch{return};
  for(const k of process.env.HK_P.split(".")){ if(d&&typeof d==="object"&&k in d)d=d[k];else return }
  if(Array.isArray(d))console.log(d.join(" "));else if(d!=null)console.log(d);
});' 2>/dev/null
  elif command -v jq >/dev/null 2>&1; then
    printf '%s' "$blob" | jq -r --arg p "$path" \
      '(try getpath($p|split(".")) catch null) // "" | if type=="array" then join(" ") else tostring end' 2>/dev/null
  fi
}

# Emit an additionalContext payload and exit. Same fallback chain.
jemit() {
  local ev="$1" text="$2"
  if command -v python3 >/dev/null 2>&1; then
    HK_E="$ev" HK_T="$text" python3 -c '
import json,os
print(json.dumps({"hookSpecificOutput":{"hookEventName":os.environ["HK_E"],
                                        "additionalContext":os.environ["HK_T"]}}))'
  elif command -v node >/dev/null 2>&1; then
    HK_E="$ev" HK_T="$text" node -e '
console.log(JSON.stringify({hookSpecificOutput:{hookEventName:process.env.HK_E,
                                                additionalContext:process.env.HK_T}}))'
  fi
  exit 0
}
