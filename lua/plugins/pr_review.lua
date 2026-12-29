-- Pull request review in its own tab page (lua/pr_review). A virtual spec: the module ships with this config, so
-- lazy.nvim registers the keys and the command and loads it on first use, or right after startup: the GitHub
-- notifications poll (lua/pr_review/notifications.lua) has to run from the start for the statusline badge. The review
-- keys sit in the Git group under <leader>gv; inside the review tab the same group lists every review action
-- (lua/pr_review/keymap.lua). <leader>gvI and :Issues open the issue screen (lua/pr_review/issue_screen.lua), whose
-- own keys are in lua/pr_review/issue_keymap.lua. <leader>gn lists the unread notifications.
return {
  {
    "pr-review",
    virtual = true,
    event = "VeryLazy",
    cmd = { "PRReview", "PRReviewBack", "PRReviewOpen", "PRReviewCopyLink", "Issues" },
    keys = {
      {
        "<leader>gvv",
        function()
          require("pr_review").pick()
        end,
        desc = "Pick a pull request to review",
      },
      {
        "<leader>gvw",
        function()
          require("pr_review").pick({ only = "review" })
        end,
        desc = "Pull requests waiting for my review",
      },
      {
        "<leader>gvb",
        function()
          require("pr_review").open("")
        end,
        desc = "Review this branch's pull request",
      },
      {
        "<leader>gvn",
        function()
          require("pr_review").prompt()
        end,
        desc = "Review a pull request by number or URL",
      },
      {
        "<leader>gvI",
        function()
          require("pr_review").issues("")
        end,
        desc = "Issues of this repository",
      },
      {
        "<leader>gvB",
        function()
          require("pr_review").back()
        end,
        desc = "Back to the pull request review",
      },
      {
        "<leader>gn",
        function()
          require("pr_review.notifications").popup()
        end,
        desc = "GitHub notifications",
      },
    },
    -- start_page: "conversation" opens a review on its description; "files" opens it on the diff.
    opts = { start_page = "conversation", relative_numbers = true, clone_dirs = { "~/Projects" } },
    config = function(_, opts)
      require("pr_review").setup(opts)
      require("pr_review.notifications").start()
    end,
  },
}
