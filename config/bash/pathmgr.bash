#!/usr/bin/env bash
# pathmgr.sh - $PATH manager built on tui.sh
#
#   source pathmgr.sh; pathmgr    live mode: q applies the new PATH to YOUR current shell
#   ./pathmgr.sh                  generate mode: q prints `export PATH=...` on stdout, so
#                                 eval "$(./pathmgr.sh)" or a paste into ~/.bashrc works
#                                 (the child inherits your real PATH, so it starts right)
#
# Keys
#   j/k up/down  move             g/G home/end    first/last      pgup/pgdn  page
#   J / K        move the entry down / up (order matters: first match wins)
#   a / i        add a directory after / before the selection
#   e            edit the selected entry         d / delete   remove it
#   D            remove duplicates (keeps the first)
#   X            remove entries that are empty or not a directory
#   u            undo                            r            reset to the starting PATH
#   q            apply (or print) and quit       Q / ctrl-c   quit, discard
#   mouse        click selects, wheel scrolls, scrollbar drags
#
# Nothing touches your real PATH until you quit with q, so a half-edited PATH can never
# break the commands the UI itself needs. tui.sh is looked up next to this file, or via
# $TUI_SH.

# _pm_dir=${BASH_SOURCE[0]%/*}
# [[ $_pm_dir == "${BASH_SOURCE[0]}" ]] && _pm_dir=.
# if [[ -z ${_TUI_LOADED:-} ]]; then
#     # shellcheck disable=SC1090
#     source "${TUI_SH:-$_pm_dir/tui.sh}" || {
#         printf 'pathmgr: cannot load tui.sh (set TUI_SH=/path/to/tui.sh)\n' >&2
#         return 1 2>/dev/null || exit 1
#     }
# fi
# unset _pm_dir


source  "$_TUI_SOURCEPATH"

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------

_PM_E=()          # current entries, in order
_PM_ORIGJ=        # the starting PATH, joined
_PM_UNDO=()       # snapshots (joined PATH strings) for undo
_PM_FLAG=() _PM_FCOL=() _PM_DUP=()
declare -gA _PM_CNT=()                     # dir -> executable count (cache)
_PM_DIRTY=0 _PM_MODE=live _PM_HINT= _PM_INT=0 _PM_APPLY=0

# _pm_split STRING: PATH string -> _PM_E (empty fields kept, "" = no entries)
_pm_split() {
    _PM_E=()
    [[ -z $1 ]] && return 0
    IFS=: read -ra _PM_E <<<"$1:"
}

# _pm_join -> REPLY
_pm_join() {
    local IFS=:
    REPLY="${_PM_E[*]}"
}

# Recompute the flag shown for each entry, and which entries duplicate an earlier one.
_pm_flags() {
    local i j n=${#_PM_E[@]} p q
    _PM_FLAG=() _PM_FCOL=() _PM_DUP=()
    for (( i = 0; i < n; i++ )); do
        p=${_PM_E[i]} _PM_FLAG[i]= _PM_FCOL[i]=0 _PM_DUP[i]=0
        for (( j = 0; j < i; j++ )); do
            q=${_PM_E[j]}
            if [[ ${p%/} == "${q%/}" ]] || { [[ -d $p && -d $q ]] && [[ $p -ef $q ]]; }; then
                _PM_DUP[i]=$(( j + 1 ))
                break
            fi
        done
        if   [[ -z $p ]];     then _PM_FLAG[i]='empty = cwd'; _PM_FCOL[i]=196
        elif [[ $p != /* ]];  then _PM_FLAG[i]='relative';    _PM_FCOL[i]=214
        elif [[ ! -e $p ]];   then _PM_FLAG[i]='missing';     _PM_FCOL[i]=196
        elif [[ ! -d $p ]];   then _PM_FLAG[i]='not a dir';   _PM_FCOL[i]=196
        elif [[ ! -r $p || ! -x $p ]]; then _PM_FLAG[i]='no access'; _PM_FCOL[i]=214
        elif (( _PM_DUP[i] )); then _PM_FLAG[i]="dup of ${_PM_DUP[i]}"; _PM_FCOL[i]=214
        fi
    done
}

# Call after every change of _PM_E.
_pm_after() {
    _pm_flags
    _pm_join
    [[ $REPLY == "$_PM_ORIGJ" ]] && _PM_DIRTY=0 || _PM_DIRTY=1
}

# Call before every change of _PM_E (for undo).
_pm_push() { _pm_join; _PM_UNDO+=("$REPLY"); }

# _pm_count DIR -> REPLY: number of executable files in DIR (cached)
_pm_count() {
    local d=$1 f c=0
    if [[ -z $d ]]; then REPLY=0; return 0; fi
    if [[ -n ${_PM_CNT[$d]+x} ]]; then REPLY=${_PM_CNT[$d]}; return 0; fi
    if [[ -d $d && -r $d ]]; then
        for f in "$d"/*; do
            [[ -f $f && -x $f ]] && (( c++ ))
        done
    fi
    _PM_CNT[$d]=$c
    REPLY=$c
}

# _pm_detail I -> REPLY: one line about entry I
_pm_detail() {
    local p=${_PM_E[$1]} c
    if [[ -z $p ]]; then
        REPLY='Empty entry: the current directory is searched. Unsafe, remove it'
    elif [[ $p != /* ]]; then
        REPLY='Relative path: resolves against whatever directory you are in'
    elif [[ ! -d $p ]]; then
        REPLY='Not an existing directory, so it can never match anything'
    elif (( _PM_DUP[$1] )); then
        REPLY="Same directory as entry ${_PM_DUP[$1]}, which already wins. Safe to remove"
    else
        _pm_count "$p"; c=$REPLY
        REPLY="$c executable file(s). Earlier entries win when names clash"
    fi
}

# ---------------------------------------------------------------------------
# Drawing
# ---------------------------------------------------------------------------
# Layout: row 1 header, rows 2..ROWS-2 list, row ROWS-1 detail, row ROWS status.

_pm_draw() {
    local rows n=${#_PM_E[@]} w pw i r li sel sbk sig p fl t head
    _tui_frame_begin
    _tui_resize_check && _tui_clear
    rows=$(( _TUI_ROWS - 3 )); (( rows < 1 )) && rows=1
    w=$(( _TUI_COLS - 1 ))                       # last column belongs to the scrollbar
    pw=$(( w - 6 - 13 )); (( pw < 4 )) && pw=4   # index column, flag column
    _tui_vp_fit "$rows" "$n"
    _tui_sb_calc "$rows" "$n" "$_TUI_VTOP" 2

    # header
    sig="H|$_TUI_COLS|$n|$_PM_DIRTY|$_PM_MODE"
    if ! _tui_row_same 1 "$sig"; then
        t=" PATH manager [$_PM_MODE]  $n entries"
        (( _PM_DIRTY )) && t+='  (modified)'
        _tui_clip "$t" "$_TUI_COLS"
        _tui_row_begin 1
        _tui_bold; _tui_fg 39; _tui_p '%s' "$REPLY"; _tui_reset
        _tui_clear_eol; _tui_row_end
    fi

    # list
    for (( i = 0; i < rows; i++ )); do
        r=$(( i + 2 )) li=$(( _TUI_VTOP + i ))
        _tui_sb_kind "$i"; sbk=$REPLY
        if (( li >= n )); then
            _tui_row_same "$r" "E|$_TUI_COLS|$sbk" && continue
            _tui_row_begin "$r"; _tui_clear_eol
            (( sbk )) && _tui_sb_put "$sbk" "$r"
            _tui_row_end
            continue
        fi
        p=${_PM_E[li]} fl=${_PM_FLAG[li]} sel=0
        (( li == _TUI_VSEL )) && sel=1
        sig="$_TUI_COLS|$li|$p|$fl|$sel|$sbk"
        _tui_row_same "$r" "$sig" && continue

        [[ -z $p ]] && p='(empty)'
        printf -v head ' %3d  ' $(( li + 1 ))
        _tui_fit "$p" "$pw"; p=$REPLY
        _tui_fit "$fl" 12; fl=$REPLY

        _tui_row_begin "$r"
        if (( sel )); then
            _tui_reverse; _tui_p '%s%s %s' "$head" "$p" "$fl"; _tui_reset
        else
            _tui_dim; _tui_p '%s' "$head"; _tui_reset
            _tui_p '%s ' "$p"
            if (( _PM_FCOL[li] )); then _tui_fg "${_PM_FCOL[li]}"; fi
            _tui_p '%s' "$fl"; _tui_reset
        fi
        _tui_clear_eol
        (( sbk )) && _tui_sb_put "$sbk" "$r"
        _tui_row_end
    done

    # detail row
    if (( n )); then
        _pm_detail "$_TUI_VSEL"; _tui_kv_row $(( _TUI_ROWS - 1 )) info "$REPLY"
    else
        _tui_kv_row $(( _TUI_ROWS - 1 )) info 'PATH is empty. Press a to add a directory'
    fi

    # status row
    if [[ -n $_TUI_PROMPT ]]; then t=$_TUI_PROMPT
    elif [[ -n $_TUI_FLASH ]]; then t="$_TUI_FLASH  |  $_PM_HINT"
    else t=$_PM_HINT; fi
    _tui_status "$t"
    _tui_frame_end
}

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------

# _pm_geom: sets rows and n in the caller and clamps selection/window
_pm_geom() {
    rows=$(( _TUI_ROWS - 3 )); (( rows < 1 )) && rows=1
    n=${#_PM_E[@]}
    _tui_vp_fit "$rows" "$n"
}

_pm_move() {   # DIRECTION (-1 up, +1 down)
    local rows n i=$_TUI_VSEL t
    _pm_geom
    i=$_TUI_VSEL t=$(( i + $1 ))
    (( n && t >= 0 && t < n )) || return 0
    _pm_push
    local tmp=${_PM_E[i]}
    _PM_E[i]=${_PM_E[t]}
    _PM_E[t]=$tmp
    _TUI_VSEL=$t
    _pm_after
}

_pm_delete() {
    local rows n i
    _pm_geom
    (( n )) || return 0
    i=$_TUI_VSEL
    _pm_push
    _PM_E=("${_PM_E[@]:0:i}" "${_PM_E[@]:i+1}")
    _pm_after
}

# _pm_clean_input TEXT -> REPLY: ~ and . expanded, surrounding blanks and a trailing / cut
_pm_clean_input() {
    local v=$1
    v=${v#"${v%%[![:space:]]*}"}
    v=${v%"${v##*[![:space:]]}"}
    [[ $v == . ]] && v=$PWD
    [[ $v == '~' || $v == '~/'* ]] && v=$HOME${v:1}
    while [[ ${#v} -gt 1 && $v == */ ]]; do v=${v%/}; done
    REPLY=$v
}

_pm_add() {   # WHERE: after | before
    local rows n pos v
    _pm_geom
    if (( n == 0 )); then pos=0
    elif [[ $1 == after ]]; then pos=$(( _TUI_VSEL + 1 ))
    else pos=$_TUI_VSEL; fi
    _tui_readline 'add directory: ' '' || { _tui_flash 'cancelled'; return 0; }
    _pm_clean_input "$_TUI_LINE"; v=$REPLY
    if [[ -z $v ]]; then _tui_flash 'empty entry ignored'; return 0; fi
    _pm_push
    _PM_E=("${_PM_E[@]:0:pos}" "$v" "${_PM_E[@]:pos}")
    _TUI_VSEL=$pos
    _pm_after
    if [[ ! -d $v ]]; then _tui_flash "$v is not an existing directory"
    elif (( _PM_DUP[pos] )); then _tui_flash "already in PATH (entry ${_PM_DUP[pos]})"
    else _tui_flash "added $v"; fi
}

_pm_edit() {
    local rows n v i
    _pm_geom
    (( n )) || return 0
    i=$_TUI_VSEL
    _tui_readline 'edit: ' "${_PM_E[i]}" || { _tui_flash 'cancelled'; return 0; }
    _pm_clean_input "$_TUI_LINE"; v=$REPLY
    if [[ -z $v ]]; then _tui_flash 'empty entry ignored (use d to delete)'; return 0; fi
    [[ $v == "${_PM_E[i]}" ]] && return 0
    _pm_push
    _PM_E[i]=$v
    _pm_after
}

_pm_dedupe() {
    local i k=0 removed=0
    local -a keep=()
    for (( i = 0; i < ${#_PM_E[@]}; i++ )); do
        if (( _PM_DUP[i] )); then (( removed++ )); else keep[k++]=${_PM_E[i]}; fi
    done
    (( removed )) || { _tui_flash 'no duplicates'; return 0; }
    _pm_push
    _PM_E=("${keep[@]}")
    _pm_after
    _tui_flash "removed $removed duplicate(s)"
}

_pm_prune() {
    local i k=0 removed=0
    local -a keep=()
    for (( i = 0; i < ${#_PM_E[@]}; i++ )); do
        if [[ -z ${_PM_E[i]} || ! -d ${_PM_E[i]} ]]; then (( removed++ )); else keep[k++]=${_PM_E[i]}; fi
    done
    (( removed )) || { _tui_flash 'every entry is an existing directory'; return 0; }
    _pm_push
    _PM_E=("${keep[@]}")
    _pm_after
    _tui_flash "removed $removed empty/missing entr(ies)"
}

_pm_undo() {
    local last=$(( ${#_PM_UNDO[@]} - 1 ))
    (( last >= 0 )) || { _tui_flash 'nothing to undo'; return 0; }
    _pm_split "${_PM_UNDO[last]}"
    unset "_PM_UNDO[last]"
    _pm_after
    _tui_flash 'undone'
}

_pm_reset() {
    _pm_push
    _pm_split "$_PM_ORIGJ"
    _pm_after
    _tui_flash 'reset to the starting PATH'
}

_pm_loop() {
    local rows n k li
    while :; do
        _tui_pending || _pm_draw
        _tui_key "$_TUI_TICK" || break
        (( _PM_INT )) && break
        k=$_TUI_KEY
        if [[ -z $k ]]; then _tui_flash_tick; continue; fi
        _pm_geom
        case $k in
            up|k)        (( _TUI_VSEL-- )) ;;
            down|j)      (( _TUI_VSEL++ )) ;;
            pgup)        (( _TUI_VSEL -= rows )) ;;
            pgdn)        (( _TUI_VSEL += rows )) ;;
            home|g)      _TUI_VSEL=0 ;;
            end|G)       _TUI_VSEL=$(( n - 1 )) ;;
            K)           _pm_move -1 ;;
            J)           _pm_move 1 ;;
            a)           _pm_add after ;;
            i|insert)    _pm_add before ;;
            e|enter)     _pm_edit ;;
            d|delete)    _pm_delete ;;
            D)           _pm_dedupe ;;
            X)           _pm_prune ;;
            u)           _pm_undo ;;
            r)           _tui_confirm 'Reset to the starting PATH?' && _pm_reset ;;
            q)           if (( n )); then _PM_APPLY=1; break
                         else _tui_flash 'PATH would be empty, add a directory first'; fi ;;
            Q)           break ;;
            click)
                if _tui_sb_press "$_TUI_MX" "$_TUI_MY"; then
                    _TUI_VTOP=$_TUI_SB_TOP
                    _tui_vp_scroll 0 "$rows" "$n"
                elif (( _TUI_MY >= 2 && _TUI_MY < 2 + rows )); then
                    li=$(( _TUI_VTOP + _TUI_MY - 2 ))
                    (( li < n )) && _TUI_VSEL=$li
                fi ;;
            wheelup)     _tui_vp_scroll -3 "$rows" "$n" ;;
            wheeldown)   _tui_vp_scroll 3 "$rows" "$n" ;;
            drag|release)
                if _tui_sb_event "$k"; then
                    _TUI_VTOP=$_TUI_SB_TOP
                    _tui_vp_scroll 0 "$rows" "$n"
                fi ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# Entry point: pathmgr [live|emit]
# ---------------------------------------------------------------------------

pathmgr() {
    local mode=${1:-live} restore= o oldint oldwinch newpath
    _PM_MODE=$mode _PM_INT=0 _PM_APPLY=0 _PM_UNDO=() _PM_CNT=()
    if [[ $mode == live ]]; then
        _PM_HINT='J/K move  a/i add  e edit  d del  D dedupe  X rm missing  u undo  r reset  q apply  Q quit'
    else
        _PM_HINT='J/K move  a/i add  e edit  d del  D dedupe  X rm missing  u undo  r reset  q print  Q quit'
    fi

    _pm_split "$PATH"
    _pm_join; _PM_ORIGJ=$REPLY
    _pm_after
    _TUI_VTOP=0 _TUI_VSEL=0

    # remember what the UI is about to change in the caller's shell
    for o in errexit nounset xtrace verbose errtrace; do
        if [[ -o $o ]]; then restore+="set -o $o;"; else restore+="set +o $o;"; fi
    done
    if shopt -q checkwinsize; then restore+='shopt -s checkwinsize;'; else restore+='shopt -u checkwinsize;'; fi
    oldint=$(trap -p INT); oldwinch=$(trap -p WINCH)

    set +o errexit +o nounset +o xtrace +o verbose +o errtrace 2>/dev/null
    trap '_PM_INT=1' INT
    _tui_trap_resize
    _TUI_REDRAW=_pm_draw

    _tui_init
    _tui_mouse_on drag
    _pm_loop
    _tui_mouse_off
    _tui_deinit

    trap - INT WINCH
    eval "$oldint"; eval "$oldwinch"
    _TUI_REDRAW=

    if (( _PM_APPLY )); then
        _pm_join; newpath=$REPLY
        if [[ $mode == live ]]; then
            PATH=$newpath
            hash -r
            printf 'PATH updated (%d entries)\n' "${#_PM_E[@]}"
        elif [[ $newpath != "$_PM_ORIGJ" ]]; then
            printf 'export PATH=%q\n' "$newpath" >&3
        fi
    fi
    eval "$restore"        # keep last: it may switch errexit/nounset back on
    return 0
}

# Hybrid guard: executed directly = generate mode. The UI is drawn on the tty and the
# command goes to the original stdout, so eval "$(./pathmgr.sh)" works.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    pathmgr emit 3>&1 >/dev/tty
fi

