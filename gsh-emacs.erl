%% SPDX-License-Identifier: GPL-3.0-or-later
%% Line transport for gsh. Compile a private copy of its entry module, replacing
%% only terminal input and raw-mode calls. The evaluator and commands are gsh's.
-module(gsh_emacs).
-export([main/0, read_line/4, raw/0, clear/0]).

main() ->
    ok = io:setopts([binary, {encoding, unicode}]),
    Paths = filelib:wildcard("build/dev/erlang/*/ebin"),
    ok = code:add_paths(Paths),
    case beam_lib:chunks(code:which(gsh), [abstract_code]) of
        {ok, {gsh, [{abstract_code, {raw_abstract_v1, Forms}}]}} ->
            {ok, _} = application:ensure_all_started(gsh),
            start(Forms);
        _ ->
            io:format(standard_error,
                      "gsh BEAM debug information is unavailable.~n"
                      "Add gsh to this project's dev dependencies.~n", []),
            halt(1)
    end.

start(Forms) ->
    %% Fail explicitly if upstream changes the editor contract.
    case lists:any(fun editor_call/1, flatten(Forms)) of
        true -> ok;
        false ->
            io:format(standard_error,
                      "Unsupported gsh: expected editor.read_line/4.~n", []),
            halt(1)
    end,
    Patched = [rewrite(Form) || Form <- Forms],
    case compile:forms(Patched, [binary, return_errors, return_warnings]) of
        {ok, gsh_emacs_shell, Binary, _Warnings} ->
            {module, gsh_emacs_shell} =
                code:load_binary(gsh_emacs_shell, "gsh_emacs_shell", Binary),
            gsh_emacs_shell:main(),
            halt(0);
        {error, Errors, Warnings} ->
            io:format(standard_error, "gsh adapter: ~p~n~p~n",
                      [Errors, Warnings]),
            halt(1)
    end.

editor_call({call, _, {remote, _,
                       {atom, _, 'gsh@internal@input@editor'},
                       {atom, _, read_line}}, Args}) -> length(Args) =:= 4;
editor_call(_) -> false.

flatten(Term) when is_tuple(Term) ->
    [Term | flatten(tuple_to_list(Term))];
flatten(Terms) when is_list(Terms) -> lists:flatmap(fun flatten/1, Terms);
flatten(_) -> [].

rewrite({attribute, Line, module, gsh}) ->
    {attribute, Line, module, gsh_emacs_shell};
rewrite({call, Line, {remote, RLine, {atom, MLine, Module},
                     {atom, FLine, Function}}, Args} = Call) ->
    case {Module, Function, length(Args)} of
        {'gsh@internal@input@editor', read_line, 4} ->
            {call, Line, {remote, RLine, {atom, MLine, gsh_emacs},
                          {atom, FLine, read_line}}, rewrite(Args)};
        {Tty, Raw, 0}
          when (Tty =:= 'etch@erlang@tty' orelse Tty =:= terminal_ffi),
               (Raw =:= enter_raw orelse Raw =:= exit_raw) ->
            {call, Line, {remote, RLine, {atom, MLine, gsh_emacs},
                          {atom, FLine, raw}}, []};
        {'gsh@internal@input@terminal', clear_screen, 0} ->
            {call, Line, {remote, RLine, {atom, MLine, gsh_emacs},
                          {atom, FLine, clear}}, []};
        _ -> rewrite_tuple(Call)
    end;
rewrite(Term) when is_tuple(Term) -> rewrite_tuple(Term);
rewrite(Terms) when is_list(Terms) -> [rewrite(T) || T <- Terms];
rewrite(Term) -> Term.

rewrite_tuple(Term) -> list_to_tuple([rewrite(T) || T <- tuple_to_list(Term)]).

raw() -> {ok, nil}.

clear() ->
    io:put_chars(<<30, "GSH-CLEAR\n">>),
    nil.

read_line(_Prompt, _History, Completions, _Previous) ->
    Encoded = [base64:encode(C) || C <- lists:usort(Completions)],
    io:put_chars([<<30, "GSH\t">>, lists:join(<<"\t">>, Encoded), <<"\n">>]),
    case io:get_line("") of
        eof -> halt(0);
        {error, Reason} -> exit({gsh_input, Reason});
        <<31, Line/binary>> ->
            base64:decode(string:trim(Line, trailing, "\r\n"));
        _ -> exit(invalid_gsh_frame)
    end.
