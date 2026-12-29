-- Linear issues in their own tab page (lua/linear), read-only. A virtual spec: the module ships with this config, so
-- lazy.nvim registers the keys and the commands and loads it on first use. It needs a personal API key in the
-- environment variable LINEAR_API_KEY. The keys inside the tab are in lua/linear/keymap.lua.
return {
  {
    "linear",
    virtual = true,
    cmd = { "Linear", "LinearRefresh" },
    keys = {
      {
        "<leader>ll",
        function()
          require("linear").open("")
        end,
        desc = "Linear issues",
      },
      {
        "<leader>ln",
        function()
          require("linear").prompt()
        end,
        desc = "Linear issue by ABC-123 or link",
      },
      {
        "<leader>l/",
        function()
          require("linear").search()
        end,
        desc = "Search Linear issues",
      },
      {
        "<leader>lc",
        function()
          require("linear").current_cycle()
        end,
        desc = "Linear current cycle",
      },
      {
        "<leader>lC",
        function()
          require("linear").cycles()
        end,
        desc = "Linear cycles of a team",
      },
    },
    -- status_order: "active" puts the statuses closest to done first, like Linear's lists; "workflow" goes from Backlog
    -- to Done, like its boards.
    opts = { status_order = "active" },
    config = function(_, opts)
      require("linear").setup(opts)
    end,
  },
}
