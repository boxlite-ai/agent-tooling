#!/usr/bin/env bash
# Presentation and decoding share the exact same question. The PR gate owns the lock.
# shellcheck source-path=SCRIPTDIR

pr_review_choice() { # plugin, pending request, rendered question, operation, hook payload
  local plugin="$1" request="$2" question="$3" operation="$4" payload="$5" card host
  # shellcheck source=hook-host.sh
  source "$plugin/.agents/lib/hook-host.sh" || return 2
  # shellcheck source=hook-interactive-prompt.sh
  source "$plugin/.agents/lib/hook-interactive-prompt.sh" || return 2
  host="$(hook_host_kind)" || return 2
  if [[ "$host" == claude ]] && hook_interactive_prompt_claude_available; then host=claude-local; fi
  card="$(jq -ce --argjson q "$question" '
    .id[:12] as $ref | ($q.options | map(.label)) as $labels |
    {codex:{questions:[{title:$q.question,options:$labels}]},
     claude:{questions:[$q]}, text:($labels | map(. + " [" + $ref + "]"))}
  ' <<<"$request")" || return 2
  if [[ "$operation" == review-card ]]; then
    printf '%s\n' "$card"
  elif [[ "$operation" == review-event ]]; then
    pr_review_event "$host" "$card" "$payload"
  else
    pr_review_instruction "$plugin" "$host" "$card" "$request"
  fi
}

pr_review_instruction() {
  local plugin="$1" host="$2" card="$3" request="$4" route deadline
  deadline="$(jq -er .deadline <<<"$request")" || return 2
  if [[ "$host" == claude-local ]]; then
    route="AskUserQuestion $(jq -c .claude <<<"$card")" || return 2
  else
    route="$(jq -r '"Offer " + (.text | join(" or "))' <<<"$card")" || return 2
    if [[ "$host" == codex ]]; then
      route="request_user_input_async $(jq -c .codex <<<"$card")
If unavailable, show the same title. $route" || return 2
    else
      route="$(jq -r '.codex.questions[0].title' <<<"$card")
$route" || return 2
    fi
  fi
  user_question render "$plugin" questions/pr-review-choice "route=$route" "deadline=$deadline"
}

pr_review_event() { # host, question formats, hook payload -> presentation or reply
  local host="$1" card="$2" payload="$3"
  jq -ce --argjson card "$card" --arg host "$host" '
    $card.codex.questions[0] as $question |
    def choice: . as $value | select($question.options | index($value) != null);
    if .hook_event_name == "UserPromptSubmit" then
      (.prompt | strings | gsub("\\A\\s+|\\s+\\z";"")) as $text |
      if $text | startswith("<send_user_message_question_reply>") then
        select($host == "codex") |
        $text | select(utf8bytelength <= 8192 and endswith("</send_user_message_question_reply>")) |
        ltrimstr("<send_user_message_question_reply>") | rtrimstr("</send_user_message_question_reply>") |
        fromjson | arrays | select(length == 1) | .[0] | objects |
        select(keys == ["answer","question","questionItemId"] and .question == $question.title) |
        select(.questionItemId | strings | fromjson | arrays | length == 3 and
          .[0] == "request_user_input_async" and (.[1] | strings | length > 0) and .[2] == 0) |
        {answer:(.answer | strings | choice)}
      else
        ($card.text | index($text) | numbers) as $i | {answer:$question.options[$i]}
      end
    else
      select($host == "claude-local" and .tool_name == "AskUserQuestion") |
      (.tool_use_id | strings | select(test("\\A[A-Za-z0-9_-]{1,200}\\z"))) as $tool |
      if .hook_event_name == "PreToolUse" then
        select(.tool_input == $card.claude) | {present:$tool}
      else
        select(.hook_event_name == "PostToolUse" and .tool_input.questions == $card.claude.questions) |
        .tool_response | select(.afkTimeoutMs == null and .followUp != true and .response == null) |
        select(.annotations[$question.title].unanswered != true and (.answers | keys == [$question.title])) |
        {tool:$tool,answer:(.answers[$question.title] | strings | choice)}
      end
    end' <<<"$payload"
}
