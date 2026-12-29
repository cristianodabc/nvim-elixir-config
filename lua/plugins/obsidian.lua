local vault_path = require("config.vault").path

local function note_id(title, dir)
  if type(title) ~= "string" then
    return require("obsidian.builtin").zettel_id()
  end

  local id = vim.trim(title):gsub("%.md$", "")

  if id == "" then
    return require("obsidian.builtin").zettel_id()
  end

  if not dir then
    return id
  end

  local base_dir = require("obsidian.path").new(dir)
  local candidate = id
  local index = 2

  while (base_dir / candidate):with_suffix(".md", true):exists() do
    candidate = string.format("%s %d", id, index)
    index = index + 1
  end

  return candidate
end

local templates_folder = "templates"
local quotes_file = "quotes.md"
local fallback_phrase = "Hear ye, hear ye: the realm awakes, and the quests await."

math.randomseed(os.time() + math.floor(vim.uv.hrtime() % 1000003))

local function random_phrase(vault)
  local ok, phrase = pcall(function()
    local file = io.open(vault .. "/" .. templates_folder .. "/" .. quotes_file, "r")

    if not file then
      return nil
    end

    local lines = {}

    for line in file:lines() do
      line = vim.trim(line)

      if line ~= "" then
        lines[#lines + 1] = line
      end
    end

    file:close()

    if #lines > 0 then
      return lines[math.random(#lines)]
    end
  end)

  if ok and type(phrase) == "string" and phrase ~= "" then
    return phrase
  end

  return fallback_phrase
end

return {
  {
    "obsidian-nvim/obsidian.nvim",
    version = "*",
    dependencies = {
      "nvim-telescope/telescope.nvim",
    },
    ft = "markdown",
    cmd = "Obsidian",
    keys = {
      { "<leader>ob", "<cmd>Obsidian backlinks<cr>", desc = "Backlinks" },
      { "<leader>od", "<cmd>Obsidian dailies<cr>", desc = "Daily notes" },
      { "<leader>on", "<cmd>Obsidian new<cr>", desc = "New note" },
      { "<leader>oo", "<cmd>Obsidian open<cr>", desc = "Open in Obsidian" },
      { "<leader>oq", "<cmd>Obsidian quick_switch<cr>", desc = "Find note" },
      { "<leader>os", "<cmd>Obsidian search<cr>", desc = "Search notes" },
      { "<leader>ot", "<cmd>Obsidian today<cr>", desc = "Today's note" },
    },
    config = function()
      local path = vault_path()

      if not path then
        vim.notify("OBSIDIAN_VAULT must point to an existing directory", vim.log.levels.WARN)
        return
      end

      require("obsidian").setup({
        legacy_commands = false,
        note_id_func = note_id,
        daily_notes = {
          date_format = "YYYY/MM/YYYY-MM-DD",
          folder = "journal",
          template = "journal",
        },
        picker = {
          name = "telescope.nvim",
        },
        templates = {
          folder = templates_folder,
          substitutions = {
            phrase = function()
              return random_phrase(path)
            end,
            -- the plugin passes no date, so it is read from the new note's file name
            skyrim_date = function(ctx)
              return require("config.skyrim_date").line(
                ctx.destination_path or ctx.partial_note.path
              )
            end,
          },
        },
        workspaces = {
          {
            path = path,
          },
        },
      })
    end,
  },
}
