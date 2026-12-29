-- Review requests: create the viewer's pending review on first use (or reuse the one GitHub already has), add a
-- comment on a line or range, reply to a thread, edit or delete one of the viewer's own comments (a line comment, pending
-- or submitted, or a comment on the pull request), resolve or unresolve a thread, and submit the review. Every request
-- is one GraphQL mutation with its input as variables.
local gh = require("pr_review.gh")

local M = {}

M.ADD_REVIEW = [[
mutation($input: AddPullRequestReviewInput!) {
  addPullRequestReview(input: $input) { pullRequestReview { id state url } }
}
]]

M.ADD_THREAD = [[
mutation($input: AddPullRequestReviewThreadInput!) {
  addPullRequestReviewThread(input: $input) { thread { id } }
}
]]

M.ADD_REPLY = [[
mutation($input: AddPullRequestReviewThreadReplyInput!) {
  addPullRequestReviewThreadReply(input: $input) { comment { id } }
}
]]

M.RESOLVE = [[
mutation($input: ResolveReviewThreadInput!) {
  resolveReviewThread(input: $input) { thread { id isResolved } }
}
]]

M.UNRESOLVE = [[
mutation($input: UnresolveReviewThreadInput!) {
  unresolveReviewThread(input: $input) { thread { id isResolved } }
}
]]

M.UPDATE_COMMENT = [[
mutation($input: UpdatePullRequestReviewCommentInput!) {
  updatePullRequestReviewComment(input: $input) { pullRequestReviewComment { id } }
}
]]

M.DELETE_COMMENT = [[
mutation($input: DeletePullRequestReviewCommentInput!) {
  deletePullRequestReviewComment(input: $input) { pullRequestReview { id } }
}
]]

M.UPDATE_ISSUE_COMMENT = [[
mutation($input: UpdateIssueCommentInput!) {
  updateIssueComment(input: $input) { issueComment { id } }
}
]]

M.DELETE_ISSUE_COMMENT = [[
mutation($input: DeleteIssueCommentInput!) {
  deleteIssueComment(input: $input) { clientMutationId }
}
]]

M.SUBMIT = [[
mutation($input: SubmitPullRequestReviewInput!) {
  submitPullRequestReview(input: $input) { pullRequestReview { id state url } }
}
]]

-- The outcomes of a review in GitHub's order. `caps` names one in the confirmation and in a failed submit.
M.EVENTS = {
  { label = "Approve", event = "APPROVE", caps = "APPROVE" },
  { label = "Comment", event = "COMMENT", caps = "COMMENT" },
  { label = "Request changes", event = "REQUEST_CHANGES", caps = "REQUEST CHANGES" },
}

local function side_of(line)
  if line.kind == "del" then
    return "LEFT", line.old
  end
  return "RIGHT", line.new
end

-- The comment position for rows `first`..`last` (1-based, in the main buffer): { path, line, side, start_line,
-- start_side }, or nil and a message. GitHub takes a range only inside one hunk of one file.
function M.comment_target(S, first, last)
  if first > last then
    first, last = last, first
  end
  local a, b = S.layout.rows[first], S.layout.rows[last]
  if not a or a.kind ~= "code" or not b or b.kind ~= "code" then
    return nil, "Put the cursor on a code line of the diff to comment."
  end
  if a.file ~= b.file or a.hunk ~= b.hunk then
    return nil, "A comment range must stay inside one hunk."
  end
  local side, line = side_of(b.line)
  local target = { path = S.pr.files[b.file].path, line = line, side = side }
  if first ~= last then
    target.start_side, target.start_line = side_of(a.line)
  end
  return target
end

-- Calls `cb(err, review_id)` with the viewer's pending review, creating it at the head commit when there is none.
-- Calls that arrive while it is being created wait for the same review instead of creating a second one.
function M.ensure_review(pr, cb)
  if pr.pending_review then
    return vim.schedule(function()
      cb(nil, pr.pending_review)
    end)
  end
  if pr.review_waiters then
    table.insert(pr.review_waiters, cb)
    return
  end
  pr.review_waiters = { cb }
  local input = { pullRequestId = pr.id, commitOID = pr.head_sha }
  gh.graphql(M.ADD_REVIEW, { input = input }, function(err, data)
    local review = data
      and data.addPullRequestReview
      and data.addPullRequestReview.pullRequestReview
    if not err and not review then
      err = "GitHub returned no review"
    end
    if not err then
      pr.pending_review = review.id
    end
    local waiters = pr.review_waiters
    pr.review_waiters = nil
    for _, waiter in ipairs(waiters) do
      waiter(err, review and review.id)
    end
  end)
end

-- Adds a comment to the pending review at `target` (from `comment_target`).
function M.add_comment(pr, target, body, cb)
  M.ensure_review(pr, function(err, review_id)
    if err then
      return cb(err)
    end
    local input = {
      pullRequestReviewId = review_id,
      path = target.path,
      body = body,
      line = target.line,
      side = target.side,
    }
    if target.start_line then
      input.startLine = target.start_line
      input.startSide = target.start_side
    end
    gh.graphql(M.ADD_THREAD, { input = input }, cb)
  end)
end

-- The request that posts one comment on a line or range at once: the REST create review comment call, which makes a
-- single-comment review on its own and never touches the viewer's pending review. (GraphQL addPullRequestReviewThread
-- without a review id would start a pending review instead, so it is not used.) `target` is from `comment_target`.
function M.comment_now_request(pr, target, body)
  local payload = {
    body = body,
    commit_id = pr.head_sha,
    path = target.path,
    line = target.line,
    side = target.side,
  }
  if target.start_line then
    payload.start_line = target.start_line
    payload.start_side = target.start_side
  end
  return {
    kind = "rest",
    method = "POST",
    path = ("repos/%s/%s/pulls/%d/comments"):format(pr.owner, pr.name, pr.number),
    body = payload,
  }
end

-- GitHub's refusal of a comment posted now, turned into what to do about it, with its own words after it.
function M.explain_comment_now_error(err)
  local lower = (err or ""):lower()
  local why
  if lower:find("part of the diff", 1, true) or lower:find("diff hunk", 1, true) then
    why =
      "that line is not part of the diff GitHub shows for this pull request; refresh with R and pick a line in the diff"
  elseif lower:find("commit_id", 1, true) or lower:find("no commit found", 1, true) then
    why = "the head commit changed since this view loaded; refresh with R and try again"
  elseif
    lower:find("http 403", 1, true)
    or lower:find("http 404", 1, true)
    or lower:find("not accessible", 1, true)
    or lower:find("must have", 1, true)
  then
    why = "you do not have permission to comment on this pull request"
  end
  return why and (why .. " (" .. err .. ")") or err
end

function M.comment_now(pr, target, body, cb)
  require("pr_review.pr_api").send(M.comment_now_request(pr, target, body), function(err)
    cb(err and M.explain_comment_now_error(err) or nil)
  end)
end

-- Replies to a thread inside the pending review, so the reply goes out with the review.
function M.reply(pr, thread_id, body, cb)
  M.ensure_review(pr, function(err, review_id)
    if err then
      return cb(err)
    end
    gh.graphql(M.ADD_REPLY, {
      input = {
        pullRequestReviewId = review_id,
        pullRequestReviewThreadId = thread_id,
        body = body,
      },
    }, cb)
  end)
end

M.ADD_PR_COMMENT = [[
mutation($input: AddCommentInput!) {
  addComment(input: $input) { commentEdge { node { id url } } }
}
]]

-- Posts a new comment on the pull request itself (the Conversation), visible to everyone at once.
function M.add_pr_comment(pr, body, cb)
  gh.graphql(M.ADD_PR_COMMENT, { input = { subjectId = pr.id, body = body } }, cb)
end

-- The request that replies to a thread at once: a normal reply to the thread's first review comment, outside any
-- pending review. `comment_id` is that comment's REST id.
function M.reply_now_request(pr, comment_id, body)
  return {
    kind = "rest",
    method = "POST",
    path = ("repos/%s/%s/pulls/%d/comments/%d/replies"):format(
      pr.owner,
      pr.name,
      pr.number,
      comment_id
    ),
    body = { body = body },
  }
end

function M.reply_now(pr, comment_id, body, cb)
  require("pr_review.pr_api").send(M.reply_now_request(pr, comment_id, body), cb)
end

-- Resolves a thread, or unresolves it when `resolved` is false. Takes effect at once, outside the review.
function M.set_resolved(thread_id, resolved, cb)
  gh.graphql(resolved and M.RESOLVE or M.UNRESOLVE, { input = { threadId = thread_id } }, cb)
end

-- Edits or deletes a comment on the pull request itself (not on a line of the diff).
function M.edit_issue_comment(id, body, cb)
  gh.graphql(M.UPDATE_ISSUE_COMMENT, { input = { id = id, body = body } }, cb)
end

function M.delete_issue_comment(id, cb)
  gh.graphql(M.DELETE_ISSUE_COMMENT, { input = { id = id } }, cb)
end

-- Edits a review comment, pending or already submitted; GitHub accepts only the author's own.
function M.edit_comment(id, body, cb)
  gh.graphql(M.UPDATE_COMMENT, { input = { pullRequestReviewCommentId = id, body = body } }, cb)
end

function M.delete_comment(id, cb)
  gh.graphql(M.DELETE_COMMENT, { input = { id = id } }, cb)
end

-- Submits the pending review with an event (COMMENT, APPROVE, REQUEST_CHANGES) and an optional summary. With no
-- pending review, creates and submits one in the same request. Calls `cb(err, review)` with the review GitHub answered,
-- `{ id, state, url }`. Only an answer with a review that is no longer pending counts as submitted.
function M.submit(pr, event, body, cb)
  local input
  if pr.pending_review then
    input = { pullRequestReviewId = pr.pending_review, event = event }
  else
    input = { pullRequestId = pr.id, commitOID = pr.head_sha, event = event }
  end
  if body and body ~= "" then
    input.body = body
  end
  gh.graphql(pr.pending_review and M.SUBMIT or M.ADD_REVIEW, { input = input }, function(err, data)
    if err then
      return cb(err)
    end
    local payload = data and (data.submitPullRequestReview or data.addPullRequestReview)
    local submitted = payload and payload.pullRequestReview
    if not submitted then
      return cb("GitHub returned no review; refresh with R to see whether it went through")
    end
    if submitted.state == "PENDING" then
      -- A retry submits this review instead of trying to create a second pending one.
      pr.pending_review = submitted.id
      return cb("GitHub kept the review pending")
    end
    pr.pending_review = nil
    cb(nil, submitted)
  end)
end

-- Every comment of the viewer's in the threads, pending or submitted: a list of { thread, comment }.
function M.own_comments(threads)
  local out = {}
  for _, thread in ipairs(threads) do
    for _, comment in ipairs(thread.comments) do
      if comment.mine then
        out[#out + 1] = { thread = thread, comment = comment }
      end
    end
  end
  return out
end

-- The viewer's pending comments: a list of { thread, comment }.
function M.pending_comments(threads)
  local out = {}
  for _, thread in ipairs(threads) do
    for _, comment in ipairs(thread.comments) do
      if comment.pending and comment.mine then
        out[#out + 1] = { thread = thread, comment = comment }
      end
    end
  end
  return out
end

return M
