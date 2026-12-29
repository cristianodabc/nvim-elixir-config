local spec

-- The plugin never stores `unread` in its tags table (the query parser rewrites it to `-read`), and `read` and `star`
-- only appear once something carries them, so the picker adds all three itself.
local BUILTIN = { "unread", "read", "star" }

-- The plugin's default query with the `+unread` word dropped, so a read or starred pick keeps the date window and limit.
local function query_without_unread(query)
  local words = {}
  for word in vim.gsplit(query, " ", { plain = true, trimempty = true }) do
    if word ~= "+unread" then
      words[#words + 1] = word
    end
  end
  return table.concat(words, " ")
end

-- The search for a picked tag: the default query (read now, so a changed default applies) plus `+tag`.
local function tag_query(tag)
  local default = vim.trim(require("feed.config").search.default_query)
  if tag == "unread" then
    return default
  end
  if tag == "read" or tag == "star" then
    default = query_without_unread(default)
  end
  return vim.trim(default .. " +" .. tag)
end

-- Every tag as `name (shown of total)`: the configured groups (shown even with no entries yet), `unread`, `read` and
-- `star`, and all tags in the plugin database. `total` is every entry ever carrying the tag; `shown` is what picking it
-- lists, from the plugin's own filter run on the pick's exact query.
local function list_tags()
  local db = require("feed.db")
  -- `filter` reloads the tags and index from disk, so reload first and let totals and shown counts read the same state.
  db:update()
  local counts = {}
  for group in pairs(spec[1].opts.feeds) do
    counts[group] = 0
  end
  for _, tag in ipairs(BUILTIN) do
    counts[tag] = 0
  end
  for tag, ids in pairs(db.tags) do
    counts[tag] = vim.tbl_count(ids)
  end
  counts.unread = math.max(#db.index - counts.read, 0)
  local tags = vim.tbl_keys(counts)
  table.sort(tags)
  local shown = {}
  for _, tag in ipairs(tags) do
    shown[tag] = #db:filter(tag_query(tag))
  end
  vim.ui.select(tags, {
    prompt = "Feed tags",
    format_item = function(tag)
      return ("%s (%d of %d)"):format(tag, shown[tag], counts[tag])
    end,
  }, function(tag)
    if tag then
      -- Not `Feed search`: that command splits its arguments on whitespace and the search takes only the first word.
      require("feed.ui").search(tag_query(tag))
    end
  end)
end

spec = {
  {
    "neo451/feed.nvim",
    cmd = "Feed",
    keys = {
      { "<leader>nf", "<cmd>Feed index<cr>", desc = "Open feed list" },
      { "<leader>ns", "<cmd>Feed search<cr>", desc = "Search/filter feeds" },
      { "<leader>nu", "<cmd>Feed update<cr>", desc = "Update all feeds" },
      { "<leader>nl", "<cmd>Feed list<cr>", desc = "List feed sources" },
      { "<leader>nt", list_tags, desc = "List feed tags" },
    },
    opts = {
      feeds = {
        news = {
          { "https://feeds.bbci.co.uk/news/world/rss.xml", name = "BBC World" },
          { "https://www.theguardian.com/world/rss", name = "The Guardian World" },
          { "https://www.aljazeera.com/xml/rss/all.xml", name = "Al Jazeera" },
          { "https://feeds.npr.org/1004/rss.xml", name = "NPR World" },
          { "https://rss.dw.com/rdf/rss-en-all", name = "DW" },
          { "https://www.france24.com/en/rss", name = "France 24" },
          { "https://www.cbc.ca/webfeed/rss/rss-world", name = "CBC World" },
          { "https://www.abc.net.au/news/feed/51120/rss.xml", name = "ABC Australia" },
        },

        tech = {
          { "https://hnrss.org/frontpage", name = "Hacker News" },
          { "https://lobste.rs/rss", name = "Lobsters" },
          { "https://www.theverge.com/rss/index.xml", name = "The Verge" },
          { "https://feeds.arstechnica.com/arstechnica/index", name = "Ars Technica" },
          { "https://simonwillison.net/atom/everything/", name = "Simon Willison" },
          { "https://littlemight.com/rss/index.xml", name = "Little Might" },
          { "https://world.hey.com/dhh/feed.atom", name = "DHH" },
        },

        ai = {
          { "https://feeds.feedburner.com/nvidiablog", name = "Nvidia Blog" },
          {
            "https://www.technologyreview.com/topic/artificial-intelligence/feed",
            name = "MIT Technology Review AI",
          },
          { "https://research.google/blog/rss/", name = "Google Research" },
          { "https://deepmind.google/blog/rss.xml", name = "DeepMind" },
          {
            "https://raw.githubusercontent.com/taobojlen/anthropic-rss-feed/main/anthropic_news_rss.xml",
            name = "Anthropic News",
          },
          {
            "https://raw.githubusercontent.com/taobojlen/anthropic-rss-feed/main/anthropic_engineering_rss.xml",
            name = "Anthropic Engineering",
          },
          { "https://status.openai.com/history.rss", name = "OpenAI Status" },
          { "https://huggingface.co/blog/feed.xml", name = "Hugging Face Blog" },
          { "https://rss.arxiv.org/rss/cs.AI", name = "arXiv cs.AI" },
          { "https://hamel.dev/index.xml", name = "Hamel Husain" },
          { "https://eugeneyan.com/rss/", name = "Eugene Yan" },
          { "https://lilianweng.github.io/index.xml", name = "Lilian Weng" },
          { "https://magazine.sebastianraschka.com/feed", name = "Ahead of AI" },
          { "https://importai.substack.com/feed", name = "Import AI" },
          { "https://www.latent.space/feed", name = "Latent Space" },
        },

        ai_releases = {
          {
            "https://github.com/anthropics/claude-code/releases.atom",
            name = "Claude Code Releases",
          },
          {
            "https://github.com/anthropics/anthropic-sdk-python/releases.atom",
            name = "Anthropic SDK Python",
          },
          { "https://github.com/openai/openai-python/releases.atom", name = "OpenAI SDK Python" },
          {
            "https://github.com/googleapis/python-genai/releases.atom",
            name = "Gemini SDK Python",
          },
        },

        elixir = {
          { "https://elixir-lang.org/atom.xml", name = "Elixir Blog" },
          { "https://dashbit.co/feed", name = "Dashbit" },
          { "https://ash-hq.org/atom.xml", name = "Ash Blog" },
          { "https://fly.io/blog/feed.xml", name = "Fly.io" },
          { "https://underjord.io/feed.xml", name = "Underjord" },
          { "https://www.erlang.org/news.xml", name = "Erlang News" },
          { "https://www.erlang.org/blog.xml", name = "Erlang Blog" },
          { "https://www.erlang-solutions.com/blog/feed/", name = "Erlang Solutions" },
        },

        security = {
          {
            "https://github.com/mirego/elixir-security-advisories/commits/main.atom",
            name = "Hex Advisories",
          },
          { "https://github.com/erlang/otp/releases.atom", name = "OTP Releases" },
          { "https://github.com/elixir-lang/elixir/releases.atom", name = "Elixir Releases" },
          { "https://www.schneier.com/feed/atom/", name = "Schneier on Security" },
          { "https://krebsonsecurity.com/feed/", name = "Krebs on Security" },
          { "https://www.cisa.gov/cybersecurity-advisories/alerts.xml", name = "CISA Alerts" },
          { "https://googleprojectzero.blogspot.com/feeds/posts/default", name = "Project Zero" },
          { "https://blog.trailofbits.com/feed/", name = "Trail of Bits" },
          { "https://blog.cloudflare.com/tag/security/rss/", name = "Cloudflare Security" },
          { "https://github.blog/security/feed/", name = "GitHub Security" },
          { "https://embracethered.com/blog/index.xml", name = "Embrace The Red" },
        },

        fp = {
          { "https://www.tweag.io/rss.xml", name = "Tweag" },
        },

        papers = {
          { "https://rss.arxiv.org/rss/cs.PL", name = "arXiv cs.PL" },
          { "https://rss.arxiv.org/rss/cs.DC", name = "arXiv cs.DC" },
        },
      },

      options = {
        index = {
          wo = {
            number = true,
            relativenumber = true,
            statuscolumn = "",
          },
        },
      },
    },
  },
}

return spec
