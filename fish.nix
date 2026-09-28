# Interactive shell helpers for tin.
{ pkgs, ... }:
{
  # CLI tools the aliases/functions below assume on PATH (bat, nvim, fzf).
  environment.systemPackages = with pkgs; [
    bat
    eza
    fzf
    neovim
    trash-cli
  ];

  programs.fish = {
    shellAliases = {
      cls = "clear";
      tml = "tmux list-sessions";
      tma = "tmux attach";
      tms = "tmux attach -t (tmux ls -F '#{session_name}: #{session_path} (#{session_windows} windows)' | fzf | cut -d: -f1)";
      l = "${pkgs.eza}/bin/eza -lh --icons=auto";
      ls = "${pkgs.eza}/bin/eza -1 --icons=auto";
      ll = "${pkgs.eza}/bin/eza -lha --icons=auto --sort=name --group-directories-first";
      la = "${pkgs.eza}/bin/eza -a --icons=auto";
      ld = "${pkgs.eza}/bin/eza -lhD --icons=auto";
      tree = "${pkgs.eza}/bin/eza --icons=auto --tree";
      cat = "bat";
      nv = "nvim";
      cp = "cp -iv";
      mv = "mv -iv";
      rm = "rm -vI";
      bc = "bc -ql";
      mkd = "mkdir -pv";
      tp = "${pkgs.trash-cli}/bin/trash-put";
      tpr = "${pkgs.trash-cli}/bin/trash-restore";
      grep = "grep --color=always";
    };

    shellInit = ''
      set -g fish_greeting
      set -gx FZF_DEFAULT_OPTS "--color=bg+:#363a4f,bg:#24273a,spinner:#f4dbd6,hl:#ed8796 --color=fg:#cad3f5,header:#ed8796,info:#c6a0f6,pointer:#f4dbd6 --color=marker:#f4dbd6,fg+:#cad3f5,prompt:#c6a0f6,hl+:#ed8796"
    '';

    interactiveShellInit = ''
      # `… G pattern` → `… | grep pattern` — global-style abbr. The NixOS fish
      # module only accepts string shellAbbrs, so the positional form is set here.
      abbr -a G --position anywhere -- '| grep'

      # tdev — open a tmux dev session (editor + terminal + build)
      function tdev
        set -l session_name (basename "$PWD" | tr '.:' '__')
        if tmux has-session -t "=$session_name" 2>/dev/null
          tmux attach-session -t "=$session_name"
          return
        end
        tmux new-session -d -s "$session_name" -c "$PWD"
        tmux rename-window -t "$session_name:1" "editor"
        tmux send-keys -t "$session_name:editor" "nvim" Enter
        tmux new-window -t "$session_name" -n "terminal" -c "$PWD"
        tmux new-window -t "$session_name" -n "build" -c "$PWD"
        tmux select-window -t "$session_name:editor"
        tmux attach-session -t "=$session_name"
      end

      # Keep the familiar persistent session without a custom system prompt.
      function mgchat
        set -l work_dir "$HOME"
        if set -q TIN_WORK_DIR
          set work_dir "$TIN_WORK_DIR"
        end
        if test -n "$TMUX"
          cd "$work_dir"; or return
          claude $argv
        else
          set -l launch (string join ' ' -- (string escape -- claude $argv))
          if tmux has-session -t '=mg' 2>/dev/null
            tmux new-window -t mg -c "$work_dir" "$launch; exec fish"; or return
            tmux attach-session -t '=mg'
          else
            tmux new-session -s mg -c "$work_dir" "$launch; exec fish"
          end
        end
      end
    '';
  };
}
