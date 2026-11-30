local function copilot_ready()
  if vim.fn.executable("node") ~= 1 then
    return false
  end

  local xdg_config = vim.env.XDG_CONFIG_HOME
  local config_dir = xdg_config and xdg_config ~= "" and xdg_config
    or (vim.fn.has("win32") == 1 and vim.env.LOCALAPPDATA)
    or vim.fn.expand("~/.config")
  return vim.fn.filereadable(config_dir .. "/github-copilot/apps.json") == 1
end

return {
  {
    "sainnhe/edge",
    lazy = false,
    priority = 1000,
    config = function()
      vim.g.edge_style = "neon"
      vim.g.edge_enable_italic = true
      vim.g.edge_disable_italic_comment = true
      -- edge 預設把 nvim-tree 側欄調暗，這裡讓它跟編輯區一致
      vim.api.nvim_create_autocmd("ColorScheme", {
        pattern = "edge",
        callback = function()
          for from, to in pairs({ NvimTreeNormal = "Normal", NvimTreeEndOfBuffer = "EndOfBuffer", NvimTreeCursorLine = "CursorLine" }) do
            vim.api.nvim_set_hl(0, from, { link = to })
          end
        end,
      })
      vim.cmd.colorscheme("edge")
    end,
  },
  {
    -- 對齊 p10k lean：透明底、無分隔箭頭、只靠前景色區分 segment
    "nvim-lualine/lualine.nvim",
    dependencies = { "nvim-tree/nvim-web-devicons" },
    config = function()
      require("config.statusline").setup()
    end,
  },
  {
    "folke/which-key.nvim",
    event = "VeryLazy",
    opts = {
      preset = "helix",
      delay = 200,
      spec = {
        { "<leader>a", group = "Agent" },
        { "<leader>b", group = "Buffer" },
        { "<leader>d", group = "Diagnostics" },
        { "<leader>m", group = "Markdown" },
        { "<leader>f", group = "Find" },
        { "<leader>g", group = "Git" },
        { "<leader>t", group = "Terminal" },
        { "<leader>u", group = "UI toggle" },
        { "<leader>w", group = "Window" },
        { "<leader>W", group = "Workspace" },
        { "<leader>y", group = "Copy path" },
      },
    },
  },
  {
    "akinsho/bufferline.nvim",
    event = "VeryLazy",
    dependencies = { "nvim-tree/nvim-web-devicons" },
    opts = {
      options = {
        mode = "buffers",
        numbers = "ordinal",
        diagnostics = "nvim_lsp",
        separator_style = "slant",
        always_show_bufferline = true,
        show_buffer_close_icons = true,
        show_close_icon = false,
        right_mouse_command = "bdelete %d",
        middle_mouse_command = "bdelete %d",
        offsets = {
          {
            filetype = "NvimTree",
            text = "File Tree",
            text_align = "left",
            separator = true,
          },
        },
      },
    },
  },
  {
    "nvim-tree/nvim-tree.lua",
    dependencies = { "nvim-tree/nvim-web-devicons" },
    opts = {
      hijack_cursor = true,
      sync_root_with_cwd = true,
      update_focused_file = {
        enable = true,
        update_root = true,
        -- workspace 中由 archipelago 接手定位，避免 root 跳到真實 repo
        exclude = function(event) return require("archipelago.integrations.nvim-tree").exclude(event) end,
      },
      on_attach = function(bufnr) require("archipelago.integrations.nvim-tree").on_attach(bufnr) end,
      view = { width = 32, side = "left" },
      renderer = { group_empty = true, highlight_git = "name" },
      filters = { dotfiles = false },
    },
    -- 右鍵選單補上新增與刪除，只在 file tree 裡出現
    config = function(_, opts)
      require("nvim-tree").setup(opts)
      -- tree 視窗不顯示 EndOfBuffer 的 ~，只影響這個視窗的 fillchars
      vim.api.nvim_create_autocmd("BufWinEnter", {
        pattern = "NvimTree_*",
        callback = function() vim.opt_local.fillchars:append({ eob = " " }) end,
      })
      local items = {
        { "New\\ File/Folder", "create" },
        { "Delete", "remove" },
      }
      for _, item in ipairs(items) do
        vim.cmd(("nnoremenu PopUp.%s <Cmd>lua require('nvim-tree.api').fs.%s()<CR>"):format(item[1], item[2]))
      end
      vim.api.nvim_create_autocmd("MenuPopup", {
        callback = function()
          local state = vim.bo.filetype == "NvimTree" and "enable" or "disable"
          for _, item in ipairs(items) do
            vim.cmd(("nmenu %s PopUp.%s"):format(state, item[1]))
          end
        end,
      })
    end,
  },
  {
    -- 全域搜尋：與 Vim 共用 fzf binary，內容搜尋走 rg
    "ibhagwan/fzf-lua",
    cmd = "FzfLua",
    dependencies = { "nvim-tree/nvim-web-devicons" },
    opts = {},
    init = function()
      -- vim.ui.select（code action、:Workspace open 等）改用 fzf，第一次呼叫時才載入
      vim.ui.select = function(...)
        require("fzf-lua").register_ui_select()
        return vim.ui.select(...)
      end
    end,
    keys = {
      -- 走 archipelago：workspace 中會跟進 hub 裡的 symlink，平常行為不變
      { "<C-p>", function() require("archipelago.integrations.fzf-lua").files() end, desc = "Find files" },
      { "<leader>ff", function() require("archipelago.integrations.fzf-lua").files() end, desc = "Find files" },
      { "<leader>fg", function() require("archipelago.integrations.fzf-lua").live_grep() end, desc = "Search text in project" },
      { "<leader>fw", function() require("archipelago.integrations.fzf-lua").grep_cword() end, desc = "Search word under cursor" },
      { "<leader>fw", function() require("archipelago.integrations.fzf-lua").grep_visual() end, mode = "v", desc = "Search selection" },
      { "<leader>fb", "<cmd>FzfLua buffers<CR>", desc = "Find buffers" },
      { "<leader>fr", "<cmd>FzfLua oldfiles<CR>", desc = "Recent files" },
      -- VSCode Ctrl-Shift-P：列出所有有描述的快捷鍵，Enter 直接執行；<leader>: 列出所有指令
      { "<leader>p", "<cmd>FzfLua keymaps<CR>", desc = "Command palette" },
      { "<leader>?", "<cmd>FzfLua keymaps<CR>", desc = "Search keymaps" },
      { "<leader>:", "<cmd>FzfLua commands<CR>", desc = "Commands" },
      -- VSCode Ctrl-Shift-O / Ctrl-T
      { "<leader>fs", "<cmd>FzfLua lsp_document_symbols<CR>", desc = "Symbols in file" },
      { "<leader>fS", "<cmd>FzfLua lsp_live_workspace_symbols<CR>", desc = "Symbols in workspace" },
    },
  },
  {
    "lewis6991/gitsigns.nvim",
    event = { "BufReadPre", "BufNewFile" },
    opts = {
      -- GitLens 風格：游標所在行尾顯示 blame
      current_line_blame = true,
      current_line_blame_opts = { delay = 300, virt_text_pos = "eol" },
      current_line_blame_formatter = "   <author>, <author_time:%R> • <summary>",
    },
    keys = {
      { "<leader>gb", "<cmd>Gitsigns blame_line full=true<CR>", desc = "Blame current line" },
      { "<leader>gB", "<cmd>Gitsigns blame<CR>", desc = "Blame whole file" },
      { "<leader>gp", "<cmd>Gitsigns preview_hunk<CR>", desc = "Preview hunk" },
      { "<leader>gt", "<cmd>Gitsigns toggle_current_line_blame<CR>", desc = "Toggle inline blame" },
      { "]h", "<cmd>Gitsigns next_hunk<CR>", desc = "Next git hunk" },
      { "[h", "<cmd>Gitsigns prev_hunk<CR>", desc = "Prev git hunk" },
    },
  },
  {
    "hrsh7th/nvim-cmp",
    event = "InsertEnter",
    dependencies = {
      "hrsh7th/cmp-buffer",
      "hrsh7th/cmp-nvim-lsp",
      "hrsh7th/cmp-path",
    },
    config = function()
      require("config.completion").setup_cmp()
    end,
  },
  {
    "neovim/nvim-lspconfig",
    event = { "BufReadPre", "BufNewFile" },
    config = function()
      require("config.lsp").setup()
    end,
  },
  {
    "zbirenbaum/copilot.lua",
    event = "InsertEnter",
    cond = copilot_ready,
    config = function()
      require("config.completion").setup_copilot()
    end,
    keys = {
      { "<leader>ap", "<cmd>CopilotToggle<CR>", desc = "Toggle Copilot suggestions" },
    },
  },
  {
    "christoomey/vim-tmux-navigator",
    lazy = false,
    keys = {
      { "<C-h>", "<cmd>TmuxNavigateLeft<cr>" },
      { "<C-j>", "<cmd>TmuxNavigateDown<cr>" },
      { "<C-k>", "<cmd>TmuxNavigateUp<cr>" },
      { "<C-l>", "<cmd>TmuxNavigateRight<cr>" },
      { "<C-\\>", "<cmd>TmuxNavigatePrevious<cr>" },
    },
  },
  {
    -- main branch 需要 tree-sitter CLI 編 parser；沒有 CLI 時只用 Neovim 內建 parser
    "nvim-treesitter/nvim-treesitter",
    branch = "main",
    lazy = false,
    build = ":TSUpdate",
    config = function()
      local langs = {
        "bash", "c", "css", "diff", "dockerfile", "gitcommit", "go", "gomod", "hcl",
        "html", "javascript", "json", "lua", "markdown", "markdown_inline", "python",
        "query", "regex", "rust", "terraform", "toml", "tsx", "typescript", "vim",
        "vimdoc", "vue", "xml", "yaml",
      }
      if vim.fn.executable("tree-sitter") == 1 then
        require("nvim-treesitter").install(langs)
      end
      vim.api.nvim_create_autocmd("FileType", {
        group = vim.api.nvim_create_augroup("miyago_treesitter", { clear = true }),
        callback = function(args)
          if pcall(vim.treesitter.start, args.buf) then
            vim.bo[args.buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
          end
        end,
      })
    end,
  },
  {
    "lukas-reineke/indent-blankline.nvim",
    main = "ibl",
    event = { "BufReadPost", "BufNewFile" },
    opts = {
      indent = { char = "│" },
      scope = { show_start = false, show_end = false },
      exclude = { filetypes = { "help", "lazy", "NvimTree", "trouble", "which-key" } },
    },
  },
  {
    -- VSCode 的 Problems 面板
    "folke/trouble.nvim",
    cmd = "Trouble",
    opts = {},
    keys = {
      { "<leader>dd", function() require("config.layout").trouble("diagnostics toggle") end, desc = "Problems (project)" },
      { "<leader>db", function() require("config.layout").trouble("diagnostics toggle filter.buf=0") end, desc = "Problems (buffer)" },
      { "<leader>ds", function() require("config.layout").trouble("symbols toggle focus=false") end, desc = "Symbols outline" },
      { "<leader>dr", function() require("config.layout").trouble("lsp toggle focus=false win.position=right") end, desc = "LSP references" },
      { "<leader>dl", function() vim.diagnostic.open_float() end, desc = "Line diagnostics" },
    },
  },
  {
    -- 資料庫客戶端（連線存在 stdpath("state")）；沒有 go，build 下載預編譯 binary
    "kndndrj/nvim-dbee",
    cmd = "Dbee",
    dependencies = { "MunifTanjim/nui.nvim" },
    build = function() require("dbee").install("curl") end,
    config = function()
      -- Neovim 0.13 移除了 BufModifiedSet，dbee 還在用；改接 OptionSet "modified"
      if vim.fn.exists("##BufModifiedSet") == 0 then
        local create = vim.api.nvim_create_autocmd
        vim.api.nvim_create_autocmd = function(events, opts)
          local list = type(events) == "table" and events or { events }
          if vim.tbl_contains(list, "BufModifiedSet") and type(opts.callback) == "function" then
            local cb = opts.callback
            opts = vim.tbl_extend("force", opts, {
              callback = function(args)
                if args.event ~= "OptionSet" or args.match == "modified" then return cb(args) end
              end,
            })
            events = vim.tbl_map(function(e) return e == "BufModifiedSet" and "OptionSet" or e end, list)
          end
          return create(events, opts)
        end
      end
      require("dbee").setup()
      -- dbee 在 QuitPre 關版面會讓 :qa 中止（要打兩次）；先關掉，再重送同一個離開指令
      vim.api.nvim_create_autocmd("QuitPre", {
        callback = function()
          local cmd = vim.fn.histget(":", -1)
          if require("dbee").is_open() and cmd:match("^%s*w?[qx]a") then
            require("dbee").close()
            vim.schedule(function() vim.cmd(cmd) end)
          end
        end,
      })
    end,
    keys = {
      { "<leader>D", function() require("dbee").toggle() end, desc = "Database (dbee)" },
    },
  },
  {
    -- 手動 format（Space F）；存檔自動 format 預設關閉，Space uF 開關。沒裝對應 formatter 時退回 LSP format
    "stevearc/conform.nvim",
    cmd = "ConformInfo",
    opts = {
      formatters_by_ft = {
        lua = { "stylua" },
        python = { "ruff_format", "black", stop_after_first = true },
        go = { "goimports", "gofmt", stop_after_first = true },
        rust = { "rustfmt" },
        sh = { "shfmt" },
        toml = { "taplo" },
        javascript = { "prettierd", "prettier", stop_after_first = true },
        typescript = { "prettierd", "prettier", stop_after_first = true },
        javascriptreact = { "prettierd", "prettier", stop_after_first = true },
        typescriptreact = { "prettierd", "prettier", stop_after_first = true },
        vue = { "prettierd", "prettier", stop_after_first = true },
        css = { "prettierd", "prettier", stop_after_first = true },
        html = { "prettierd", "prettier", stop_after_first = true },
        json = { "prettierd", "prettier", stop_after_first = true },
        yaml = { "prettierd", "prettier", stop_after_first = true },
        markdown = { "prettierd", "prettier", stop_after_first = true },
      },
      default_format_opts = { lsp_format = "fallback" },
      format_on_save = function()
        if not vim.g.miyago_autoformat then
          return
        end
        return { timeout_ms = 1000 }
      end,
    },
    keys = {
      { "<leader>F", function() require("conform").format({ async = true }) end, mode = { "n", "v" }, desc = "Format" },
      {
        "<leader>uF",
        function()
          vim.g.miyago_autoformat = not vim.g.miyago_autoformat
          vim.notify("Format on save: " .. (vim.g.miyago_autoformat and "on" or "off"))
        end,
        desc = "Toggle format on save",
      },
    },
  },
  {
    -- 編輯器背景圖（kitty graphics，需 Ghostty／kitty 與 magick）；本機有 ~/Project/Active/Packages/seaglass.nvim 時用 local 版
    "miyago9267/seaglass.nvim",
    dev = true,
    lazy = false,
    cond = vim.fn.has("nvim-0.12") == 1,
    opts = function()
      local image = vim.fn.expand("~/.warp/themes/Monika.png")
      return {
        image = image,
        opacity = 0.3,
        dim = 0.76, -- 圖壓暗 76% 再疊 30%：比主題底色暗，人物看得出但不搶字
        blur = 2,
        enabled = vim.uv.fs_stat(image) ~= nil,
      }
    end,
  },
  {
    -- 滑鼠拖曳分隔線記住大小、雙擊還原、拖 winbar 交換／搬移視窗；本機有 ~/Project/Active/Packages/driftwood.nvim 時用 local 版
    "miyago9267/driftwood.nvim",
    dev = true,
    lazy = false,
    opts = { winbar = true },
  },
  {
    -- multi-root workspace；本機有 ~/Project/Active/Packages/archipelago.nvim 時用 local 版（見 init.lua 的 dev）
    "miyago9267/archipelago.nvim",
    dev = true,
    lazy = false,
    opts = {},
    keys = {
      { "<leader>Wo", "<cmd>Workspace open<CR>", desc = "Open workspace" },
      {
        "<leader>Wn",
        function()
          vim.ui.input({ prompt = "New workspace name: " }, function(name)
            if name and name ~= "" then require("archipelago").create(name) end
          end)
        end,
        desc = "New workspace",
      },
      -- 在 file tree 上按會加入游標所在的資料夾；沒開 workspace 時自動開一個未存檔的 untitled
      { "<leader>Wa", function() require("archipelago").add() end, desc = "Add folder" },
      -- fzf 選資料夾：預設 zoxide 常用目錄，<C-f> 切成 fd 全搜，<Tab> 多選
      { "<leader>WA", function() require("archipelago.integrations.fzf-lua").add_folder() end, desc = "Add folder (fzf)" },
      { "<leader>Wr", "<cmd>Workspace remove<CR>", desc = "Remove folder" },
      { "<leader>Wl", "<cmd>Workspace list<CR>", desc = "List folders" },
      { "<leader>Ws", "<cmd>Workspace save<CR>", desc = "Save workspace" },
      { "<leader>Wc", "<cmd>Workspace close<CR>", desc = "Close workspace" },
      -- 右鍵被 terminal 吃掉時的鍵盤版 Copy Path；visual 會帶上行號範圍
      { "<leader>yp", "<cmd>CopyPath<CR>", desc = "Copy absolute path" },
      { "<leader>yr", "<cmd>CopyRelativePath<CR>", desc = "Copy relative path" },
      { "<leader>yp", ":CopyPath<CR>", mode = "v", desc = "Copy absolute path:lines" },
      { "<leader>yr", ":CopyRelativePath<CR>", mode = "v", desc = "Copy relative path:lines" },
    },
  },
  {
    -- VSCode sticky scroll：捲動時把所在的 function / class 標頭釘在頂端
    "nvim-treesitter/nvim-treesitter-context",
    event = { "BufReadPost", "BufNewFile" },
    opts = { max_lines = 3, multiline_threshold = 1, trim_scope = "inner" },
    keys = {
      { "<leader>ut", "<cmd>TSContext toggle<CR>", desc = "Toggle sticky scroll" },
    },
  },
  {
    -- Markdown 預覽：在浮動視窗跑 Leaf TUI（需要 leaf 執行檔，setup_neovim.sh 會裝）
    "charliie-dev/leaf.nvim",
    dependencies = { "folke/snacks.nvim" },
    cmd = "Leaf",
    keys = {
      { "<leader>mp", "<cmd>Leaf<CR>", desc = "Markdown preview (Leaf)" },
    },
    config = function()
      -- 插件在 lf 沒被佔用時會自己綁 lf；l 是移動鍵，綁了會讓每次按 l 都要等 timeout
      pcall(vim.keymap.del, "n", "lf")
    end,
  },
  {
    -- 固定區塊版面：左 tree、右 agent dock、底部面板；編輯器欄以外的視窗由 edgy 搬進對應區塊
    -- 單一插槽（同區只顯示一個）由 config.layout 在各開窗入口處理，不靠 edgy
    "folke/edgy.nvim",
    event = "VeryLazy",
    opts = function()
      local layout = require("config.layout")
      return {
        animate = { enabled = false },
        options = {
          left = { size = 32 },
          -- 30% 在窄視窗（SSH、分割的 terminal）只剩三十幾欄，agent 的 TUI 會被擠扁；至少給 80 欄，但不超過一半
          right = {
            size = function()
              local cols = vim.o.columns
              return math.max(math.floor(cols * 0.30), math.min(80, math.floor(cols / 2)))
            end,
          },
          bottom = { size = 12 },
        },
        left = {
          { ft = "NvimTree", title = "File Tree" },
        },
        right = {
          { ft = "snacks_terminal", title = "Claude", filter = layout.is_claude_win },
          { ft = "miyago_agent", title = "Agent", filter = layout.is_agent_win },
        },
        bottom = {
          { ft = "miyago_terminal", title = "Terminal", filter = layout.is_panel_win },
          { ft = "trouble", title = "Problems", filter = layout.is_trouble_win },
        },
      }
    end,
    config = function(_, opts)
      -- edgy 預設的 check_main 會把最近的檔案 buffer 再開出來；改成留空的編輯視窗（見 config.layout）
      local layout = require("config.layout")
      require("edgy.editor").check_main = layout.ensure_editor
      require("edgy").setup(opts)
      layout.setup()
      -- `nvim .` 只有 tree 時，補一個空的編輯視窗（像 VSCode 開資料夾），tree 回到 32 欄
      vim.schedule(function()
        layout.ensure_main({ keep_focus = true })
      end)
    end,
  },
  {
    "coder/claudecode.nvim",
    lazy = false,
    cond = function() return vim.fn.executable("claude") == 1 end,
    opts = { terminal = { split_side = "right", split_width_percentage = 0.30 } },
  },
}
