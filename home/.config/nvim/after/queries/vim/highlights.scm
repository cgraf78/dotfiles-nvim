;; extends

; night-owl colors Vim commands as @command, but its own query lists them as
; node names only an older parser had. These patterns restore that color; a
; colorscheme that does not define @command is unaffected.
((command name: (command_name) @command)
  ; Flow control keeps its keyword color, abbreviations included.
  (#not-lua-match? @command "^call?$")
  (#not-lua-match? @command "^retu[r]?n?$")
  (#not-lua-match? @command "^finis?h?$")
  (#not-lua-match? @command "^th[r]?o?w?$")
  (#not-lua-match? @command "^break?$")
  (#not-lua-match? @command "^cont?i?n?u?e?$")
  (#set! "priority" 200))

((command_modifier name: (command_name) @command)
  (#set! "priority" 200))

((set_statement name: (command_name) @command)
  (#set! "priority" 200))

((autocmd_statement name: (command_name) @command)
  (#set! "priority" 200))

((command_statement name: (command_name) @command)
  (#set! "priority" 200))

((augroup_statement "augroup" @command)
  (#set! "priority" 200))
