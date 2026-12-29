local vault_path = require("config.vault").path

-- Org's default prefix, <Leader>o, belongs to the Obsidian maps, so Org uses <Leader>a (agenda), which nothing else
-- maps. Every Org mapping, global and in Org buffers, hangs off this prefix.
local prefix = "<leader>a"

-- The agenda lives in the vault so it syncs with it; nil when OBSIDIAN_VAULT is unset or its folder is missing.
local function agenda_dir()
  local vault = vault_path()

  if vault then
    return vault .. "/agenda"
  end
end

-- The HOLIDAY keyword gets its own cyan so it never reads as a TODO or a DONE. The colors are explicit because a theme
-- group such as Special follows the palette and can land on the same red as TODO. Bold matches Org's TODO and DONE.
-- Org redefines its groups on every colorscheme change, so this runs after each colorscheme and background change.
local function holiday_color()
  local fg = vim.o.background == "light" and "#0184bc" or "#56b6c2"
  vim.api.nvim_set_hl(0, "@org.keyword.face.HOLIDAY", { fg = fg, bold = true })
end

-- Run an Org action, or say in one line why there is no agenda when the vault is not there.
local function org_action(action)
  return function()
    if not agenda_dir() then
      vim.notify(
        "No agenda: OBSIDIAN_VAULT must point to an existing directory",
        vim.log.levels.WARN
      )
      return
    end

    require("orgmode").action(action)
  end
end

return {
  {
    "nvim-orgmode/orgmode",
    version = "*",
    ft = "org",
    cmd = "Org",
    keys = {
      { prefix .. "a", org_action("agenda.prompt"), desc = "Agenda" },
      { prefix .. "c", org_action("capture.prompt"), desc = "Capture to agenda inbox" },
    },
    config = function()
      local dir = agenda_dir()

      require("orgmode").setup({
        org_agenda_files = dir and { dir .. "/**/*" } or {},
        org_default_notes_file = dir and dir .. "/inbox.org" or nil,
        -- HOLIDAY sits in the done group, so a holiday never counts as an open task. It needs a face here for the
        -- plugin to give it a highlight group; holiday_color sets the real color.
        org_todo_keywords = { "TODO", "|", "DONE", "HOLIDAY" },
        org_todo_keyword_faces = { HOLIDAY = ":weight bold" },
        mappings = {
          prefix = prefix,
          -- The keys above own the two global maps, so they load Org on first use and carry the vault check.
          global = {
            org_agenda = false,
            org_capture = false,
          },
        },
      })

      holiday_color()
      local group = vim.api.nvim_create_augroup("OrgHolidayColor", { clear = true })
      vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = holiday_color })
      vim.api.nvim_create_autocmd(
        "OptionSet",
        { group = group, pattern = "background", callback = holiday_color }
      )
    end,
  },
}
