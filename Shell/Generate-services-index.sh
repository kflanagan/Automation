#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVICES_FILE="${SCRIPT_DIR}/services.txt"
OUTPUT_FILE="${1:-./index.html}"
OUTPUT_DIR="$(dirname "$OUTPUT_FILE")"

if [[ ! -r "$SERVICES_FILE" ]]; then
    echo "Error: services file is not readable: $SERVICES_FILE" >&2
    exit 1
fi

if [[ ! -d "$OUTPUT_DIR" || ! -w "$OUTPUT_DIR" ]]; then
    echo "Error: output directory does not exist or is not writable: $OUTPUT_DIR" >&2
    exit 1
fi

escape_html() {
    local text=$1
    text=${text//&/\&amp;}
    text=${text//</\&lt;}
    text=${text//>/\&gt;}
    text=${text//\"/\&quot;}
    text=${text//\'/\&#39;}
    printf '%s' "$text"
}

TEMP_FILE=$(mktemp "${OUTPUT_DIR}/.index.html.XXXXXX")
trap 'rm -f "$TEMP_FILE"' EXIT

{
    cat <<'HTML_HEADER'
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Home Server Services</title>
  <style>
    :root { color-scheme: dark; }
    body { background: #121212; color: #f1f1f1; font-family: system-ui, sans-serif; margin: 2rem auto; max-width: 60rem; padding: 0 1rem; }
    h1 { margin-bottom: 1.5rem; }
    ul { display: grid; gap: .75rem; grid-template-columns: repeat(auto-fit, minmax(14rem, 1fr)); list-style: none; padding: 0; }
    li { align-items: center; background: #263746; border: 1px solid #40566b; border-radius: .5rem; box-sizing: border-box; display: flex; min-height: 7rem; padding: 1rem; }
    a { color: #fff; font-size: 1.4rem; font-weight: 700; }
    a:hover { color: #d6eaff; }
  </style>
</head>
<body>
  <h1>Home Server Services</h1>
  <ul>
HTML_HEADER

    while IFS=':' read -r service endpoint || [[ -n "${service:-}" ]]; do
        service=${service%$'\r'}
        endpoint=${endpoint%$'\r'}
        service="${service#"${service%%[![:space:]]*}"}"
        service="${service%"${service##*[![:space:]]}"}"
        endpoint="${endpoint#"${endpoint%%[![:space:]]*}"}"
        endpoint="${endpoint%"${endpoint##*[![:space:]]}"}"

        [[ -z "$service" || "$service" == \#* ]] && continue
        if [[ ! "$service" =~ ^[A-Za-z0-9.-]+$ ]]; then
            echo "Error: invalid service name in $SERVICES_FILE: $service" >&2
            exit 1
        fi
        if [[ ! "$endpoint" =~ ^([0-9]{1,5})(/[^[:space:]]*)?$ ]] ||
            (( 10#${BASH_REMATCH[1]} < 1 || 10#${BASH_REMATCH[1]} > 65535 )); then
            echo "Error: invalid service endpoint for $service in $SERVICES_FILE: $endpoint" >&2
            exit 1
        fi

        scheme=http
        [[ "${BASH_REMATCH[1]}" == "443" ]] && scheme=https
        url="${scheme}://${service}:${endpoint}"
        printf '    <li><a href="%s" target="_blank" rel="noopener noreferrer">%s</a></li>\n' \
            "$(escape_html "$url")" "$(escape_html "$service")"
    done < "$SERVICES_FILE"

    cat <<'HTML_FOOTER'
  </ul>
</body>
</html>
HTML_FOOTER
} > "$TEMP_FILE"

chmod 644 "$TEMP_FILE"
mv -f "$TEMP_FILE" "$OUTPUT_FILE"
trap - EXIT
echo "Service index generated in $OUTPUT_FILE"
