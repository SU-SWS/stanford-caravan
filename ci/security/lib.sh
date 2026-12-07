#!/usr/bin/env bash
#
# Helpers shared by the scripts. Source it; don't run it.

# Print a value from the site's drush/drush.yml, one line per list item.
# Prints nothing when the key is missing.
#
#   drush_yml command.sws.options.git-url
drush_yml() {
  local file="${DRUSH_YML:-drush/drush.yml}"
  [[ -f "$file" ]] || return 0
  if python3 -c 'import yaml' 2> /dev/null; then
    python3 -I -c '
import sys, yaml
value = yaml.safe_load(open(sys.argv[1])) or {}
for key in sys.argv[2].split("."):
    value = value.get(key) if isinstance(value, dict) else None
for item in value if isinstance(value, list) else ([] if value is None else [value]):
    print(item)
' "$file" "$1"
  else
    # mikefarah yq, preinstalled on GitHub's Ubuntu runners. Quote each key
    # so names like git-url work.
    local path
    path=$(awk -F. '{ for (i = 1; i <= NF; i++) printf "[\"%s\"]", $i }' <<< "$1")
    yq -r ".${path} | select(. != null) | ((select(tag == \"!!seq\") | .[]), select(tag != \"!!seq\"))" "$file"
  fi
}

# The install profile drupal:install uses for a site: the site's sws.yml,
# then project.profile in drush.yml, then stanford_profile.
site_profile() {
  local site="$1" profile=""
  if [[ -f "docroot/sites/$site/sws.yml" ]]; then
    profile=$(DRUSH_YML="docroot/sites/$site/sws.yml" drush_yml site.profile)
  fi
  [[ -n "$profile" && "$profile" != null ]] || profile=$(drush_yml project.profile)
  [[ -n "$profile" && "$profile" != null ]] || profile=$(drush_yml command.site.install.profile)
  [[ -n "$profile" && "$profile" != null ]] || profile=stanford_profile
  echo "$profile"
}

# Escape text for Slack mrkdwn.
slack_escape() {
  sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
}

# Is any Slack destination configured?
slack_configured() {
  [[ -n "${SLACK_BOT_TOKEN:-}" && -n "${SLACK_CHANNEL:-}" ]] || [[ -n "${SLACK_WEBHOOK_URL:-}" ]]
}

# Split mrkdwn text on stdin into section blocks (a JSON array). Slack sections
# hold 3000 characters and a message 50 blocks, so paragraphs are packed into
# sections of up to 2900 characters, and a longer paragraph is split by line.
slack_sections() {
  jq -Rs '
    def pack($sep): reduce .[] as $p ([];
      if length > 0 and ((.[-1] | length) + ($p | length) + ($sep | length)) <= 2900
      then .[-1] += $sep + $p else . + [$p] end);
    [split("\n\n")[] | select(test("\\S"))
      | if length <= 2900 then . else (split("\n") | map(.[:2900]) | pack("\n") | .[]) end]
    | pack("\n\n")
    | if length > 49 then .[:49] + ["…(see the workflow run)"] else . end
    | map({type: "section", text: {type: "mrkdwn", text: .}})'
}

# Call a Slack Web API method with a JSON payload file, using SLACK_BOT_TOKEN.
# The token goes through curl's config on stdin, not its arguments.
slack_api() {
  printf 'header = "Authorization: Bearer %s"\n' "$SLACK_BOT_TOKEN" \
    | curl -sS --fail-with-body -K - -H 'Content-Type: application/json; charset=utf-8' \
      --data @"$2" "https://slack.com/api/$1"
}

# slack_send <summary.json> <details.md>
#
# Post a short summary, with the details beside it. <summary.json> is a
# message payload (text and blocks); <details.md> is mrkdwn, paragraphs
# separated by blank lines, and may be empty.
#
# With SLACK_BOT_TOKEN and SLACK_CHANNEL, posts the summary to the channel and
# the details as a reply in its thread. Otherwise, or if that post fails,
# posts one message to SLACK_WEBHOOK_URL with the details in an attachment,
# which Slack folds behind "Show more".
slack_send() {
  local summary="$1" details="$2" dir resp ts
  dir=$(dirname "$summary")
  if [[ -n "${SLACK_BOT_TOKEN:-}" && -n "${SLACK_CHANNEL:-}" ]]; then
    jq --arg channel "$SLACK_CHANNEL" '. + {channel: $channel, unfurl_links: false}' "$summary" > "$dir/slack-api.json"
    if resp=$(slack_api chat.postMessage "$dir/slack-api.json") && ts=$(jq -er 'select(.ok) | .ts' <<< "$resp"); then
      echo "Posted the summary to $SLACK_CHANNEL."
      [[ -s "$details" ]] || return 0
      slack_sections < "$details" \
        | jq --arg channel "$SLACK_CHANNEL" --arg ts "$ts" \
          '{channel: $channel, thread_ts: $ts, unfurl_links: false, text: "Details", blocks: .}' > "$dir/slack-thread.json"
      if resp=$(slack_api chat.postMessage "$dir/slack-thread.json") && jq -e '.ok' <<< "$resp" > /dev/null; then
        echo "Posted the details in its thread."
      else
        echo "::warning::Couldn't post the Slack details in the thread: $(jq -r '.error // empty' <<< "$resp" 2> /dev/null)"
      fi
      return 0
    fi
    echo "::warning::Couldn't post to Slack with SLACK_BOT_TOKEN: $(jq -r '.error // empty' <<< "$resp" 2> /dev/null)"
    [[ -n "${SLACK_WEBHOOK_URL:-}" ]] && echo "Using SLACK_WEBHOOK_URL instead."
  fi
  if [[ -z "${SLACK_WEBHOOK_URL:-}" ]]; then
    echo "::warning::No Slack message sent: set SLACK_BOT_TOKEN and SLACK_CHANNEL, or SLACK_WEBHOOK_URL."
    return 1
  fi
  jq --rawfile details "$details" '
    if ($details | test("\\S")) then . + {attachments: [{
      color: "#8c1515",
      mrkdwn_in: ["text"],
      text: (if ($details | length) > 7500 then $details[:7500] + "\n…(see the workflow run)" else $details end)
    }]} else . end' "$summary" > "$dir/slack-webhook.json"
  curl -sS --fail-with-body -X POST -H 'Content-Type: application/json' --data @"$dir/slack-webhook.json" "$SLACK_WEBHOOK_URL"
  echo
}
