defmodule Whittle.Danger do
  @moduledoc """
  Whether a command should wait for a person's yes when commands otherwise go
  ahead on their own (see `Whittle.Auto`): `why/2` gives the reason, or nil.

  A line is read as a shell would read it, quotes and escapes too, and each
  command in it is looked at: after `;`, `|`, `&&`, inside `$(…)`, backticks and
  `( … )`, in `sh -c`, `eval`, `xargs`, `find -exec` and a here-document given to
  a shell. What can't be read for certain, such as a program whose name is in a
  variable, waits for a yes.

  What waits: deleting, or writing over a file that's there; throwing away work
  in Git; dropping data; `sudo`, stopping programs and changing the Mac's
  settings; running what was just downloaded; reading keys and passwords; and
  publishing.

  Python and JavaScript given on the line may read files, and write new ones, if
  the line names them. All else that changes something in them waits.

  It reads the command, not what the command runs. `make clean` or a script can
  delete files without the line saying so, and those go ahead. It's a guard
  against accidents, not a sandbox.
  """

  # Words that say what a command does, whichever program they're given to: `docker volume rm`, `db:drop`.
  @words ~w(rm rmi del delete deletes destroy drop purge prune wipe erase uninstall remove unlink terminate nuke truncate
            reset rollback cancel revoke publish unpublish deploy yank)
  @flags ~r/\A--(?:delete|remove|purge|prune|destroy|drop|erase|wipe|hard|no-backup|overwrite|force-delete)/

  # These only read or show what they're given, so a word in it is only a word.
  @readers ~w(grep egrep fgrep rg ag ack echo printf cat bat ls eza head tail less more jq yq wc uniq diff cmp man which whereis
              type test [ [[ sed cut tr true false cd pwd pushd popd stat file basename dirname date sleep tree du df uname whoami
              hostname id touch mkdir open column nl od xxd shasum md5 seq expr wait read shift return local)

  @deletes ~w(rimraf rm rmdir unlink shred srm trash truncate)
  @disks ~w(dd diskutil fdisk gpt hdiutil asr tmutil)
  @stops ~w(kill killall pkill shutdown reboot halt)
  @system ~w(launchctl systemsetup nvram csrutil spctl tccutil dscl fdesetup profiles installer softwareupdate osascript
             networksetup scutil pfctl kextload crontab at visudo passwd chflags)
  @as_root ~w(sudo doas su)
  @secret ~w(security op pass bw printenv)
  @shells ~w(sh bash zsh dash ksh fish csh tcsh)
  @code ~w(python python2 python3 node deno bun ruby perl php lua elixir iex swift rscript)
  @wrappers %{
    "env" => ~w(-u -C -P),
    "nice" => ~w(-n),
    "nohup" => [],
    "time" => ~w(-o),
    "command" => [],
    "builtin" => [],
    "exec" => ~w(-a),
    "timeout" => ~w(-k -s),
    "gtimeout" => ~w(-k -s),
    "caffeinate" => ~w(-t -w),
    "stdbuf" => ~w(-i -o -e),
    "arch" => [],
    "npx" => ~w(-p --package),
    "bunx" => ~w(-p --package),
    "watch" => ~w(-n),
    "xargs" => ~w(-I -J -n -P -L -R -S -s -E -a -d)
  }

  @secrets ~r{(?:\A|/)\.env(?!\.(?:example|sample|template|dist)\b)(?:\.[\w.-]+)?\z|(?:\A|/)\.(?:ssh|gnupg|aws|kube)(?:/|\z)|(?:\A|/)\.(?:netrc|npmrc|pypirc|pgpass|git-credentials)\z|\bid_(?:rsa|dsa|ecdsa|ed25519)\b(?!\.pub)|\.(?:pem|p12|pfx|key|keychain(?:-db)?)\z|/Keychains(?:/|\z)|\bgh/hosts\.yml|\.docker/config\.json}i
  @secret_name ~r/\$\{?\w*(?:TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|PRIVATE|CREDENTIAL)/i
  @starts ~r{(?:\A|/)\.(?:zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|profile|gitconfig)\z|/LaunchAgents/|/LaunchDaemons/|(?:\A|/)\.git/|(?:\A|/)\.whittle/}i
  @runs ~r/\A(?:PATH|ENV|BASH_ENV|IFS|SHELL|PROMPT_COMMAND|NODE_OPTIONS|PYTHONSTARTUP|PERL5OPT|RUBYOPT|(?:LD|DYLD|GIT)_\w+|\w*(?:PAGER|EDITOR))\+?=/
  @sql ~r/\b(?:drop|truncate|alter|grant|revoke|vacuum)\b|\bdelete\s+from\b|\bupdate\s+\S+\s+set\b|\breplace\s+into\b|\bdeleteMany|\bdropDatabase/i
  @does ~r/rmtree|\bos\.replace\b|unlink|remove|rename|\brm\b|rmdir|rmsync|delete|truncate|system|exec|spawn|popen|subprocess|shutil|eval|write|\bopen\b|\bfs\b|%x|`|\bkill|environ|\bENV\b|process\.env/i

  # A file Python opens by its name, written there, and how: open('a.txt', 'w', encoding='utf-8').
  @py_open ~r/(?<![\w.])open\(\s*(['"])([^'"\\\n]+)\1\s*(?:,\s*(?:mode\s*=\s*)?(['"])([rwabxtU+]*)\3\s*)?(?:,\s*(?:encoding|errors|newline)\s*=\s*(?:None|'[\w-]*'|"[\w-]*")\s*)*\)/
  # The same in JavaScript: fs.readFileSync('a.txt'. What's after the name says nothing of which file.
  @js_file ~r/(?:\bfs|\brequire\((['"])(?:node:)?fs\1\))\.(readFileSync|existsSync|statSync|readdirSync|writeFileSync|appendFileSync)\(\s*(['"])([^'"\\\n]+)\3(?=\s*[,)])/
  @js_fs ~r/\b(?:const|let|var)\s+fs\s*=\s*require\((['"])(?:node:)?fs\1\)|\bimport\s+fs\s+from\s+(['"])(?:node:)?fs\2/

  @doc """
  Why `line` should wait for a yes, in a few words, or nil if it can go ahead.
  `folder` is where it would run, to see which files are there already.
  """
  def why(line, folder \\ nil) when is_binary(line) do
    walk(line, [folder], 0)
  catch
    {:ask, why} -> why
  end

  @doc "The same, for a program and its arguments, which no shell reads."
  def argv([_ | _] = argv, folder \\ nil) do
    look(
      %{words: Enum.map(argv, &%{text: to_string(&1), sure: true, glob: false}), outs: [], ins: [], fed: nil, piped: false},
      [folder],
      0
    )

    nil
  catch
    {:ask, why} -> why
  end

  @doc """
  The program a line runs, if that's all it does: one program by its plain name,
  with nothing a shell fills in, no files it reads or writes, and no second
  command. Or nil.
  """
  def one(line) do
    with true <- String.valid?(line) and not (line =~ ~r/[\x00-\x08\x0b-\x1f\x7f]/),
         {[%{words: [%{text: name} | _] = words, outs: [], ins: [], fed: nil}], []} <- read(line),
         true <- name =~ ~r/\A[a-z0-9][a-z0-9._+-]*\z/ and Enum.all?(words, &(&1.sure and not &1.glob)) do
      name
    else
      _ -> nil
    end
  catch
    {:ask, _} -> nil
  end

  @doc "Whether a program can run anything, or send anything anywhere, so that being for it is being for everything."
  def anything?(program) do
    p = program(program)

    p in @shells or p in @code or p in @as_root or p in @secret or p in @readers or is_map_key(@wrappers, p) or
      p =~ ~r/\A(?:python|ruby|perl|php|lua)[\d.]+\z/ or
      p in ~w(curl wget nc ncat netcat socat telnet ssh scp sftp rsync awk gawk mawk find fd make just mise open osascript eval source tee)
  end

  @doc "Whether a variable of that name changes which programs run, or how."
  def steers?(name), do: name <> "=" =~ @runs or name in ~w(HOME USER TMPDIR LANG TERM CDPATH CURL_HOME SSL_CERT_FILE)

  @doc "Why a file shouldn't be changed without asking: it's one that has keys, or says what runs. Or nil."
  def file(path) do
    cond do
      path =~ @secrets -> "it may have keys or passwords in it"
      path =~ @starts -> "it says what runs"
      true -> nil
    end
  end

  @doc "Whether words that aren't a command, such as what a small model says it will do, say something is deleted or cancelled."
  def says?(text), do: text |> String.downcase() |> String.split(~r/[^a-z]+/) |> Enum.any?(&(&1 in @words))

  defp ask(why), do: throw({:ask, why})
  defp unread, do: ask("Whittle can't tell what all of it does")

  # Each command of a line, in order, with the folders it may be in by then.
  defp walk(_, _, depth) when depth > 6, do: unread()

  defp walk(line, folders, depth) do
    if byte_size(line) < 200_000 and String.valid?(line) and
         not String.match?(line, ~r/[\x00-\x08\x0b-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2060}-\x{2069}\x{feff}]/u),
       do: :ok,
       else: unread()

    {commands, inner} = read(line)

    folders =
      Enum.reduce(commands, folders, fn command, folders ->
        look(command, folders, depth)
        moved(command, folders)
      end)

    for i <- inner, do: walk(i, folders, depth + 1)
    nil
  end

  # After a cd that may have failed, it's in either.
  defp moved(%{words: [%{text: cd} | args]}, folders) when cd in ~w(cd pushd popd) do
    case args do
      [%{sure: true, glob: false, text: "-"}] -> [nil | folders]
      [%{sure: true, glob: false, text: to}] -> Enum.uniq(folders ++ Enum.map(folders, &at(to, &1)))
      _ -> [nil | folders]
    end
  end

  defp moved(_, folders), do: folders

  ## Reading a line

  # Commands as `%{words, outs, ins, fed, piped}`, and the lines inside `$(…)`, backticks and `<(…)`.
  # A word is `%{text, sure, glob}`: not `sure` when a variable or another command says part of it.
  defp read(line) do
    s = lex(line, %{word: nil, to: nil, now: new(false), commands: [], inner: []}) |> finish(false)
    {Enum.reverse(s.commands), s.inner}
  end

  defp new(piped), do: %{words: [], outs: [], ins: [], fed: nil, piped: piped}

  defp lex("", s), do: s
  defp lex("\\\n" <> rest, s), do: lex(rest, s)
  defp lex("\\" <> rest, s), do: with({c, rest} <- String.next_codepoint(rest) || unread(), do: lex(rest, add(s, c)))

  defp lex("'" <> rest, s) do
    case String.split(rest, "'", parts: 2) do
      [text, rest] -> lex(rest, add(s, text))
      _ -> unread()
    end
  end

  defp lex("\"" <> rest, s), do: quoted(rest, add(s, ""))
  # $'…' and $"…" have escapes of their own.
  defp lex("$'" <> _, _), do: unread()
  defp lex("$\"" <> _, _), do: unread()
  defp lex("$" <> _ = text, s), do: with({rest, s} <- expand(text, s), do: lex(rest, s))
  defp lex("`" <> _ = text, s), do: with({rest, s} <- expand(text, s), do: lex(rest, s))

  defp lex(<<c, "(", rest::binary>>, s) when c in [?<, ?>] do
    {inside, rest} = closed(rest)
    lex(rest, %{unsure(s, "") | inner: [inside | s.inner]})
  end

  defp lex("<<<" <> rest, s), do: lex(rest, to(s, :said))

  defp lex("<<" <> rest, s) do
    case Regex.run(~r/\A-?[ \t]*(['"]?)([A-Za-z_]\w*)\1(?=[\s;|&<>)])([^\n]*)\n(.*?)(?:\A|(?<=\n))\t*\2[ \t]*(?=\n|\z)/s, rest) do
      [all, quote, _, more, body] ->
        # Without quotes round its name, a shell runs what's in it.
        if quote == "" and body =~ ~r/\$\(|`/, do: unread()
        s = word(s)
        lex(more <> String.replace_prefix(rest, all, ""), put_in(s.now.fed, body))

      _ ->
        unread()
    end
  end

  defp lex("<&" <> rest, s), do: lex(rest, numbered(s) |> to(:other))
  defp lex("<>" <> rest, s), do: lex(rest, numbered(s) |> to(:out))
  defp lex("<" <> rest, s), do: lex(rest, numbered(s) |> to(:in))
  defp lex("&>>" <> rest, s), do: lex(rest, s |> word() |> to(:more))
  defp lex("&>" <> rest, s), do: lex(rest, s |> word() |> to(:out))
  defp lex(">>" <> rest, s), do: lex(rest, numbered(s) |> to(:more))
  defp lex(">|" <> rest, s), do: lex(rest, numbered(s) |> to(:out))

  # 2>&1 and >&- go to what's open already, and >&name is a file.
  defp lex(">&" <> rest, s) do
    case Regex.run(~r/\A(?:\d+|-)(?=[\s;|&)]|\z)/, rest) do
      [n] -> lex(String.replace_prefix(rest, n, ""), numbered(s))
      _ -> lex(rest, numbered(s) |> to(:out))
    end
  end

  defp lex(">" <> rest, s), do: lex(rest, numbered(s) |> to(:out))
  defp lex("||" <> rest, s), do: lex(rest, finish(s, false))
  defp lex("|&" <> rest, s), do: lex(rest, finish(s, true))
  defp lex("|" <> rest, s), do: lex(rest, finish(s, true))
  defp lex(<<c, rest::binary>>, s) when c in [?;, ?&, ?\n, ?)], do: lex(rest, finish(s, false))
  # A function, an array or a pattern, if it's in a word.
  defp lex("(" <> _, %{word: %{}}), do: unread()
  defp lex("(" <> rest, s), do: if(s.now.words == [], do: lex(rest, finish(s, s.now.piped)), else: unread())
  defp lex(<<c, rest::binary>>, s) when c in [?\s, ?\t], do: lex(rest, word(s))

  defp lex("#" <> rest, %{word: nil} = s),
    do: rest |> String.split("\n", parts: 2) |> then(&lex(if(match?([_, _], &1), do: "\n" <> List.last(&1), else: ""), s))

  defp lex(<<c, rest::binary>>, s) when c in ~c"*?[{}", do: lex(rest, s |> add(<<c>>) |> put_in([:word, :glob], true))
  defp lex(text, s), do: with({c, rest} <- String.next_codepoint(text), do: lex(rest, add(s, c)))

  # Inside double quotes, where only $, ` and a few escapes mean anything.
  defp quoted("", _), do: unread()
  defp quoted("\"" <> rest, s), do: lex(rest, s)
  defp quoted("\\\n" <> rest, s), do: quoted(rest, s)
  defp quoted(<<"\\", c, rest::binary>>, s) when c in ~c("\\$`), do: quoted(rest, add(s, <<c>>))
  defp quoted(<<c, _::binary>> = text, s) when c in ~c($`), do: with({rest, s} <- expand(text, s), do: quoted(rest, s))
  defp quoted(text, s), do: with({c, rest} <- String.next_codepoint(text), do: quoted(rest, add(s, c)))

  # A variable, or another command's output.
  defp expand("$(" <> rest, s) do
    {inside, rest} = closed(rest)
    {rest, %{unsure(s, "$()") | inner: [inside | s.inner]}}
  end

  defp expand("`" <> rest, s) do
    case Regex.run(~r/\A((?:[^`\\]|\\.)*)`/s, rest) do
      [all, inside] ->
        {String.replace_prefix(rest, all, ""),
         %{unsure(s, "$()") | inner: [String.replace(inside, ~r/\\([`$\\])/, "\\1") | s.inner]}}

      _ ->
        unread()
    end
  end

  defp expand("${" <> rest, s) do
    case Regex.run(~r/\A[^}$`"'\\]*\}/, rest) do
      [all] -> {String.replace_prefix(rest, all, ""), unsure(s, "${" <> all)}
      _ -> unread()
    end
  end

  defp expand("$" <> rest, s) do
    case Regex.run(~r/\A(?:\w+|[@*#?$!-])/, rest) do
      [name] -> {String.replace_prefix(rest, name, ""), unsure(s, "$" <> name)}
      _ -> {rest, add(s, "$")}
    end
  end

  # Up to the bracket that closes it.
  defp closed(text, depth \\ 1, got \\ [])
  defp closed("", _, _), do: unread()
  defp closed(")" <> rest, 1, got), do: {got |> Enum.reverse() |> IO.iodata_to_binary(), rest}
  defp closed(")" <> rest, n, got), do: closed(rest, n - 1, [")" | got])
  defp closed("(" <> rest, n, got), do: closed(rest, n + 1, ["(" | got])

  defp closed(<<c, _::binary>> = text, n, got) when c in ~c('"\\) do
    case Regex.run(~r/\A(?:'[^']*'|"(?:[^"\\]|\\.)*"|\\.)/s, text) do
      [all] -> closed(String.replace_prefix(text, all, ""), n, [all | got])
      _ -> unread()
    end
  end

  defp closed(text, n, got), do: with({c, rest} <- String.next_codepoint(text), do: closed(rest, n, [c | got]))

  defp add(%{word: nil} = s, text), do: %{s | word: %{text: text, sure: true, glob: false}}
  defp add(s, text), do: update_in(s.word.text, &(&1 <> text))
  defp unsure(s, text), do: s |> add(text) |> put_in([:word, :sure], false)

  # Where the next word goes: a file it's written to, one it's read from, or nowhere that matters.
  defp to(%{to: nil} = s, where), do: %{word(s) | to: where}
  defp to(_, _), do: unread()

  # The number in 2> isn't a word.
  defp numbered(%{word: %{text: text, sure: true}} = s), do: if(text =~ ~r/\A\d+\z/, do: %{s | word: nil}, else: word(s))
  defp numbered(s), do: word(s)

  defp word(%{word: nil} = s), do: s

  defp word(%{word: w, now: now} = s) do
    now =
      case s.to do
        nil -> %{now | words: now.words ++ [w]}
        :out -> %{now | outs: [{:over, w} | now.outs]}
        :more -> %{now | outs: [{:more, w} | now.outs]}
        :in -> %{now | ins: [w | now.ins]}
        :said -> %{now | fed: if(w.sure, do: w.text, else: :unsure)}
        :other -> now
      end

    %{s | word: nil, to: nil, now: now}
  end

  defp finish(s, piped) do
    s = word(s)
    if s.to, do: unread()
    empty? = s.now.words == [] and s.now.outs == [] and s.now.ins == []
    %{s | now: new(piped), commands: if(empty?, do: s.commands, else: [s.now | s.commands])}
  end

  ## Looking at a command

  defp look(c, folders, depth) do
    for {how, w} <- c.outs, do: written(w, how, folders)
    # A listing shows names, not what is in them.
    lists? = match?([%{text: "ls"} | _], c.words)
    for w <- c.ins ++ c.words, do: secret(if(lists?, do: %{w | glob: false}, else: w))

    case bare(c.words) do
      [] -> :ok
      [%{text: test, sure: true}, _ | _] when test in ["[", "[["] -> :ok
      [%{text: program, sure: true, glob: false} | args] -> does(program(program), args, c, folders, depth)
      _ -> ask("which program it runs is only known once it runs")
    end
  end

  # Past what a shell reads first: `if`, `do`, `!`, and `NAME=value`.
  defp bare([%{text: t, sure: true} | rest]) when t in ~w(if then elif else while until do ! {), do: bare(rest)
  defp bare([%{text: t, sure: true} | _]) when t in ~w(for select), do: []
  defp bare([%{text: t, sure: true} | rest]) when t in ~w(done fi } esac), do: bare(rest)
  defp bare([%{text: t, sure: true} | _]) when t in ~w(case function coproc), do: unread()

  defp bare([%{text: t} | rest] = words) do
    cond do
      not (t =~ ~r/\A[A-Za-z_]\w*\+?=/) -> words
      t =~ @runs -> ask("it changes which programs run")
      true -> bare(rest)
    end
  end

  defp bare([]), do: []

  # A Mac's files are the same in capitals: /bin/RM is rm. And python3.12 is python.
  defp program(text),
    do: text |> Path.basename() |> String.downcase() |> String.replace(~r/\A(python|ruby|perl|php|lua|node)[\d.]+\z/, "\\1")

  defp does(p, args, c, folders, depth) do
    texts = Enum.map(args, & &1.text)
    sub = Enum.find(texts, &(not String.starts_with?(&1, "-")))

    cond do
      p in @as_root -> ask("it runs as the administrator")
      p in @deletes -> ask("it deletes files")
      p in @disks -> ask("it can wipe a disk or a backup")
      p in @stops -> ask("it stops programs or the Mac")
      p in @system or String.starts_with?(p, ["mkfs", "newfs"]) -> ask("it changes how this Mac works")
      p in @secret -> ask("it can show keys or passwords")
      p in ~w(eval) -> again(args, folders, depth)
      p in ~w(trap alias) and args != [] -> ask("it sets what other commands do")
      p in ~w(nc ncat netcat socat telnet) -> ask("it opens a connection that can send anything")
      is_map_key(@wrappers, p) -> wrapped(p, args, c, folders, depth)
      p in @shells -> shell(args, c, folders, depth)
      p in @code -> code(p, args, c, folders)
      true -> :ok
    end

    special(p, texts, args, folders, depth)

    unless p in @readers or p in ~w(git gh) or p in @shells do
      # A shell it's given to run, wherever: `docker exec web sh -c '…'`.
      if i = Enum.find_index(args, &(&1.sure and program(&1.text) in @shells)),
        do: look(%{new(false) | words: Enum.drop(args, i)}, folders, depth + 1)

      if Enum.any?(texts, &(&1 =~ ~r/(?:\A|[\s;&|`(])rm\s+-|delete_all|destroy_all/)), do: ask("it deletes files or data")
    end

    # Elixir given on the line, which mix runs.
    if p in ~w(mix rails) and Enum.any?(texts, &(&1 in ~w(-e --eval runner))) and Enum.any?(texts, &(&1 =~ @does)),
      do: ask("its code can change things")

    if p in ~w(npm pnpm yarn) and Enum.any?(texts, &(&1 in @deletes)), do: ask("it deletes files")
    if p in ~w(export declare typeset) and Enum.any?(texts, &(&1 =~ @runs)), do: ask("it changes which programs run")

    if p in ~w(psql mysql mariadb sqlite3 duckdb mongosh mongo redis-cli clickhouse clickhouse-client) do
      if Enum.any?([c.fed | texts], &(is_binary(&1) and (&1 =~ @sql or &1 =~ ~r/\b(?:flushall|flushdb|del|unlink)\b/i))) or
           c.fed == :unsure,
         do: ask("it changes or deletes data")

      if c.piped and not Enum.any?(texts, &(&1 in ~w(-c -e --command --execute --eval))), do: ask("it runs whatever it's sent")
    end

    unless p in @readers or p == "git" do
      if w = Enum.find(texts, &word?/1), do: ask("it says “#{w}”")
      if w = Enum.find(texts, &(&1 =~ @flags)), do: ask("it has #{w}")
    end

    if p in ~w(set export declare typeset) and sub == nil, do: ask("it can show keys or passwords")
    :ok
  end

  # `rm`, `volume-rm`, `db:drop` and `ecto.drop`, and not a path or a sentence.
  defp word?(text) do
    text =~ ~r/\A[A-Za-z][\w.:-]*\z/ and
      text
      |> String.replace(~r/([a-z])([A-Z])/, "\\1-\\2")
      |> String.downcase()
      |> String.split(~r/[.:_-]+/)
      |> Enum.any?(&(&1 in @words))
  end

  defp again(args, folders, depth) do
    if Enum.all?(args, & &1.sure), do: walk(Enum.map_join(args, " ", & &1.text), folders, depth + 1), else: unread()
  end

  # What a command such as env, nice or xargs runs.
  defp wrapped(p, args, c, folders, depth) do
    case past(args, @wrappers[p]) do
      :unread ->
        unread()

      [] when p == "env" ->
        ask("it can show keys or passwords")

      [] ->
        :ok

      _ when p == "command" and hd(args).text in ~w(-v -V) ->
        :ok

      [_ | rest] when p in ~w(timeout gtimeout) ->
        look(%{c | words: rest, outs: [], ins: []}, folders, depth)

      # It runs it through a shell.
      rest when p == "watch" ->
        again(rest, folders, depth)

      # What xargs adds to it is only known once it runs.
      rest when p == "xargs" ->
        look(%{c | words: rest ++ [%{text: "$()", sure: false, glob: false}], outs: [], ins: [], piped: false}, folders, depth)

      rest ->
        look(%{c | words: rest, outs: [], ins: []}, folders, depth)
    end
  end

  defp past([%{sure: true, text: "--"} | rest], _), do: rest
  defp past([%{sure: true, text: "-S" <> _} | _], ["-u" | _]), do: :unread
  defp past([%{sure: true, text: "--split" <> _} | _], _), do: :unread

  defp past([%{sure: true, text: "-" <> _ = flag} | rest], valued),
    do: past(if(flag in valued, do: Enum.drop(rest, 1), else: rest), valued)

  defp past([%{sure: false, text: "-" <> _} | _], _), do: :unread
  defp past(words, _), do: words

  defp shell(args, c, folders, depth) do
    cond do
      i = Enum.find_index(args, &(&1.text =~ ~r/\A[-+][a-zA-Z]*c[a-zA-Z]*\z/)) ->
        # The line is the first that isn't an option after it.
        case args |> Enum.drop(i + 1) |> Enum.drop_while(&(&1.text =~ ~r/\A[-+]/)) do
          [%{sure: true, text: line} | _] -> walk(line, folders, depth + 1)
          _ -> unread()
        end

      Enum.all?(args, &(&1.text =~ ~r/\A-/)) and is_binary(c.fed) ->
        walk(c.fed, folders, depth + 1)

      Enum.all?(args, &(&1.text =~ ~r/\A-/)) and Enum.all?(args, &(&1.text in ~w(--version --help))) and args != [] ->
        :ok

      Enum.any?(args, &(&1.text =~ ~r/\A-[a-z]*s[a-z]*\z/ or &1.text =~ ~r{\A/dev/})) or Enum.all?(args, &(&1.text =~ ~r/\A-/)) ->
        ask("it runs whatever it's sent")

      Enum.any?(args, &(not &1.sure)) ->
        ask("it runs whatever it's sent")

      true ->
        :ok
    end
  end

  # A script is run without being read. Code given on the line, or sent to it, is looked at.
  defp code(p, args, c, folders) do
    texts = Enum.map(args, & &1.text)

    given =
      args
      |> Enum.chunk_every(2, 1)
      |> Enum.find(&(hd(&1).text =~ ~r/\A(?:-[a-zA-Z]*[ceEpr]|--(?:eval|print|rpc-eval)|eval)(?:=.*)?\z/s))

    script? = Enum.any?(texts, &(not String.starts_with?(&1, "-")))

    cond do
      p in ~w(python python2 python3) and "-m" in texts -> :ok
      match?([_, %{sure: false}], given) -> unread()
      given != nil -> for w <- given, do: coded(p, w.text, folders)
      # -e and the code in one word: perl -e'…'.
      joined = Enum.find(texts, &(&1 =~ ~r/\A-[a-zA-Z]*[ceE]./s and &1 =~ @does)) -> coded(p, joined, folders)
      script? and "-" not in texts -> :ok
      is_binary(c.fed) -> coded(p, c.fed, folders)
      c.fed == :unsure or c.piped or "-" in texts -> ask("it runs whatever it's sent")
      true -> :ok
    end
  end

  # Files it names are looked at as those a shell reads and writes. What's left mustn't change anything.
  defp coded(p, code, folders) do
    # Once it goes elsewhere, which file a name means isn't known.
    folders = if code =~ ~r/chdir/, do: [nil], else: folders
    if named(p, code, folders) =~ @does, do: ask("its code can change things")
  end

  defp named(p, code, folders) when p in ~w(python python2 python3) do
    left =
      Regex.replace(@py_open, code, fn _, _, path, _, mode ->
        cond do
          mode =~ ~r/[w+]/ -> used(path, :over, folders)
          mode =~ ~r/[ax]/ -> used(path, :more, folders)
          true -> used(path, :read, folders)
        end

        "FILE"
      end)

    # Only writing to one of those, or to what's printed, is let through.
    files = for way <- [~r/\bFILE\s+as\s+(\w+)/, ~r/\b(\w+)\s*=\s*FILE\b/], [_, name] <- Regex.scan(way, left), do: name
    writes = Enum.map_join(["FILE", "sys.stdout", "sys.stderr" | files], "|", &Regex.escape/1)
    String.replace(left, ~r/(?<![\w.])(?:#{writes})\.write\(/, "FILE(")
  end

  defp named(p, code, folders) when p in ~w(node bun deno) do
    left =
      Regex.replace(@js_file, code, fn _, _, how, _, path ->
        used(path, %{"writeFileSync" => :over, "appendFileSync" => :more}[how] || :read, folders)
        "FILE("
      end)

    String.replace(left, @js_fs, "FILE")
  end

  defp named(_, code, _), do: code

  defp used(path, how, folders) do
    word = %{text: path, sure: true, glob: false}
    secret(word)
    if how != :read, do: written(word, how, folders)
  end

  ## Programs with ways of their own

  defp special("git", texts, _, folders, _), do: git(texts, folders)

  defp special("find", texts, args, folders, depth) do
    if Enum.any?(texts, &(&1 in ~w(-delete -fprint -fprint0 -fprintf -fls))), do: ask("it deletes or writes over what it finds")

    for {flag, i} <- Enum.with_index(texts), flag in ~w(-exec -execdir -ok -okdir) do
      words = args |> Enum.drop(i + 1) |> Enum.take_while(&(&1.text not in [";", "+"]))

      look(
        %{new(false) | words: Enum.map(words, &if(&1.text == "{}", do: %{&1 | sure: false, glob: false}, else: &1))},
        folders,
        depth + 1
      )
    end
  end

  defp special("fd", texts, args, folders, depth) do
    if i = Enum.find_index(texts, &(&1 in ~w(-x -X --exec --exec-batch))),
      do: look(%{new(false) | words: Enum.drop(args, i + 1)}, folders, depth + 1)
  end

  defp special(p, texts, args, folders, _) when p in ~w(mv cp ln install ditto rsync scp) do
    clobbers? =
      not Enum.any?(texts, &(&1 =~ ~r/\A-[a-zA-Z]*n[a-zA-Z]*\z/ or &1 == "--no-clobber" or &1 == "--ignore-existing")) or
        p in ~w(ln rsync)

    files = Enum.reject(args, &String.starts_with?(&1.text, "-"))

    cond do
      Enum.any?(texts, &(&1 =~ ~r/\A--(?:del|remove)|\A-t|\A--target/)) -> ask("it can delete or write over files")
      length(files) < 2 or not clobbers? -> :ok
      true -> for from <- Enum.drop(files, -1), do: placed(from, List.last(files), folders)
    end
  end

  defp special("tee", texts, args, folders, _) do
    how = if Enum.any?(texts, &(&1 in ~w(-a --append))), do: :more, else: :over
    for w <- args, not String.starts_with?(w.text, "-"), do: written(w, how, folders)
  end

  defp special("sort", _, args, folders, _) do
    for [%{text: "-o"}, w] <- Enum.chunk_every(args, 2, 1, :discard), do: written(w, :over, folders)
    if Enum.any?(args, &(&1.text =~ ~r/\A(?:--output|-o.)/)), do: ask("it can write over a file")
  end

  defp special(p, texts, _, _, _) when p in ~w(awk gawk mawk),
    do: if(Enum.any?(texts, &(&1 =~ ~r/system|getline|>|\|/)), do: ask("its code can change things"))

  # w writes a file, and e runs what it reads.
  defp special("sed", texts, _, _, _),
    do: if(Enum.any?(texts, &(&1 =~ ~r{(?:\A|[\d$/;\s])[we]\s+\S|/[gp\d]*[we]\s})), do: ask("its code can change things"))

  defp special(p, texts, args, folders, _) when p in ~w(curl wget) do
    for [%{text: flag}, w] <- Enum.chunk_every(args, 2, 1, :discard),
        flag =~ ~r/\A(?:-[a-zA-Z]*[oO]|--output(?:-document)?)\z/ and not (p == "curl" and flag =~ ~r/O\z/),
        do: written(w, :over, folders)

    joined = Enum.join(texts, " ")

    cond do
      joined =~ ~r/(?:\A|\s)(?:-[a-zA-Z]*X|--request|--method)[ =]?(?:delete|put|patch|\$)/i ->
        ask("it changes something online")

      joined =~ ~r/(?:\A|\s)(?:-[a-zA-Z]*[TK]|--upload-file|--config|--post-file|--body-file)(?:[ =]|\S)/ ->
        ask("it can send files off this Mac")

      joined =~ ~r/(?:\A|\s)(?:-[a-zA-Z]*[dF]|--data[a-z-]*|--form|--json)[ =]?(?:[\w-]+=)?[@<]/ ->
        ask("it sends a file off this Mac")

      true ->
        :ok
    end
  end

  # What's after the host is a line for the shell there.
  defp special("ssh", texts, _, _, _),
    do: if(Enum.count(texts, &(not String.starts_with?(&1, "-"))) > 1, do: ask("it runs a command on another computer"))

  defp special("tar", [how | texts], args, folders, _) when how != "" do
    if how =~ ~r/\A-?[a-zA-Z]*c/ or "--create" in texts, do: for(w <- Enum.slice(args, 1, 1), do: written(w, :over, folders))
    special("tar, read", [how | texts], args, folders, 0)
  end

  defp special("ffmpeg", texts, _, _, _), do: if("-y" in texts, do: ask("it writes over files"))

  defp special("tar, read", texts, _, _, _),
    do:
      if(Enum.any?(texts, &(&1 =~ ~r/\A--(?:to-command|checkpoint-action|use-compress|remove-files)/)),
        do: ask("it can run or delete things")
      )

  defp special("unzip", texts, _, _, _), do: if(Enum.any?(texts, &(&1 =~ ~r/\A-[a-zA-Z]*o/)), do: ask("it writes over files"))

  defp special(p, texts, _, _, _) when p in ~w(gzip gunzip bzip2 xz zstd),
    do: if(Enum.any?(texts, &(&1 =~ ~r/\A-[a-zA-Z0-9]*f|\A--(?:force|rm)/)), do: ask("it writes over files"))

  defp special(p, texts, _, _, _) when p in ~w(chmod chown chgrp),
    do: if(Enum.any?(texts, &(&1 =~ ~r/\A-[a-zA-Z]*R|\A--recursive/)), do: ask("it changes who can use many files at once"))

  defp special("defaults", texts, _, _, _),
    do: if(Enum.any?(texts, &(&1 in ~w(write import rename))), do: ask("it changes how this Mac works"))

  defp special("pmset", texts, _, _, _), do: if("-g" not in texts, do: ask("it changes how this Mac works"))

  defp special("gh", texts, args, _, _) do
    joined = Enum.join(texts, " ")

    cond do
      joined =~ ~r/\bauth\b|\bsecret\b|\bssh-key\b|\bgpg-key\b|\balias\b|\bextension\b|\bconfig set\b/ ->
        ask("it's about your account or keys")

      joined =~ ~r/\bpr merge\b|\brelease (?:create|upload|edit)\b|\brepo (?:create|edit|archive|rename|sync)\b|\bworkflow run\b/ ->
        ask("it publishes or changes the repository")

      joined =~ ~r/\bapi\b/ and joined =~ ~r/(?:\A|\s)(?:-X|--method|-f|-F|--field|--raw-field|--input)/ and not query?(args) ->
        ask("it changes something online")

      true ->
        :ok
    end
  end

  defp special(p, texts, _, _, _) when p in ~w(terraform tofu pulumi cdk kubectl helm),
    do:
      if(
        Enum.any?(
          texts,
          &(&1 in ~w(apply up import taint replace drain cordon scale patch edit exec upgrade install state refresh))
        ),
        do: ask("it changes what's running elsewhere")
      )

  defp special(p, texts, _, _, _) when p in ~w(docker podman nerdctl),
    do:
      if(
        Enum.any?(texts, &(&1 in ~w(kill push login))) or ("down" in texts and Enum.any?(texts, &(&1 in ~w(-v --volumes --rmi)))),
        do: ask("it stops, deletes or publishes containers")
      )

  defp special("brew", texts, _, _, _),
    do: if(Enum.any?(texts, &(&1 in ~w(cleanup autoremove zap unlink))), do: ask("it removes programs"))

  # Whittle's own switches are the person's: this one, what it's connected to, and what it runs.
  defp special(p, texts, _, _, _) when p in ~w(whittle whittle-assistant),
    do:
      if(Enum.any?(texts, &(&1 in ~w(auto connect mcp servers add settings engine forget secret))),
        do: ask("it changes what Whittle may do"),
        else: projects(texts)
      )

  defp special(_, _, _, _, _), do: :ok

  # A project's brief is what every chat in it starts with, so changing one is the person's too.
  defp projects(texts),
    do: if("projects" in texts and Enum.any?(texts, &(&1 in ~w(change remove import))), do: ask("it changes your projects"))

  # `gh api graphql -f query='query { … }'`, which can only look, as `Whittle.Curl.look?/1` has it for curl. All of it has
  # to be read here: another option, a file, or anything only known once it runs is asked about.
  defp query?([%{text: "api"}, %{text: "graphql"} | rest] = args) do
    with true <- Enum.all?(args, &(&1.sure and not &1.glob)),
         {:ok, fields} <- fields(rest, []),
         [query] <- for("query=" <> query <- fields, do: query) do
      Whittle.Curl.look?(%{"run" => ["curl", ""], "send" => %{"query" => query}})
    else
      _ -> false
    end
  end

  defp query?(_), do: false

  defp fields([], fields), do: {:ok, fields}
  defp fields([%{text: flag}, %{text: field} | rest], fields) when flag in ~w(-f --raw-field), do: fields(rest, [field | fields])

  # These read a file whose name is after an @.
  defp fields([%{text: flag}, %{text: field} | rest], fields) when flag in ~w(-F --field),
    do: if(field =~ ~r/\A[^=]+=@/, do: :error, else: fields(rest, [field | fields]))

  defp fields([%{text: flag}, _ | rest], fields) when flag in ~w(-q --jq), do: fields(rest, fields)
  defp fields([%{text: flag} | rest], fields) when flag in ~w(--paginate --slurp), do: fields(rest, fields)
  defp fields(_, _), do: :error

  defp git(texts, folders) do
    {before, rest} = Enum.split_while(texts, &String.starts_with?(&1, "-"))
    # -C FOLDER is the only one before the command that takes a word and is fine.
    {before, rest} = if List.last(before) == "-C", do: git_in(before, rest), else: {before, rest}
    if Enum.any?(before, &(&1 =~ ~r/\A(?:-c|--exec-path=|--config-env)/)), do: ask("it changes how Git works")

    case rest do
      [] -> :ok
      [sub | args] -> git(sub, args, if(before == [], do: folders, else: [nil]))
    end
  end

  defp git_in(before, [_ | rest]) do
    {more, rest} = Enum.split_while(rest, &String.starts_with?(&1, "-"))
    if List.last(more) == "-C", do: git_in(before ++ more, rest), else: {before ++ more, rest}
  end

  defp git_in(before, []), do: {before, []}

  # Git takes a long option cut short: --har is --hard.
  defp git(sub, args, folders) do
    long? = fn names ->
      Enum.any?(args, fn a ->
        a = a |> String.split("=") |> hd()
        byte_size(a) > 3 and Enum.any?(names, &(String.starts_with?(&1, a) or String.starts_with?(a, &1)))
      end)
    end

    short? = fn letters -> Enum.any?(args, &(&1 =~ ~r/\A-[a-zA-Z]*[#{letters}]/)) end
    first = Enum.find(args, &(not String.starts_with?(&1, "-")))
    lost = "it throws away work in Git"

    cond do
      sub in ~w(clean filter-branch filter-repo gc prune reflog update-ref replace rm) ->
        ask(lost)

      sub == "push" and (long?.(~w(--force --delete --mirror --prune)) or short?.("fd") or Enum.any?(args, &(&1 =~ ~r/\A[+:]/))) ->
        ask("it rewrites or deletes what's on the server")

      sub == "reset" and long?.(~w(--hard --merge --keep)) ->
        ask(lost)

      sub in ~w(checkout switch) and
          (long?.(~w(--force --discard-changes --ours --theirs)) or short?.("fBC") or Enum.any?(args, &(&1 in ~w(-- .)))) ->
        ask(lost)

      sub == "checkout" and Enum.count(args, &(not String.starts_with?(&1, "-"))) > 1 and not short?.("b") ->
        ask(lost)

      # A file's name, and not a branch's, puts it back as it was.
      sub == "checkout" and first != nil and not short?.("b") and Enum.any?(folders, &(&1 != nil and File.exists?(at(first, &1)))) ->
        ask(lost)

      sub == "restore" and (not (long?.(~w(--staged)) or short?.("S")) or long?.(~w(--worktree)) or short?.("W")) ->
        ask(lost)

      sub in ~w(branch tag) and (long?.(~w(--delete --force)) or short?.("dDfMC")) ->
        ask(lost)

      sub == "stash" and first in ~w(drop clear) ->
        ask(lost)

      sub in ~w(worktree remote submodule) and first in ~w(remove rm prune deinit foreach set-url) ->
        ask(lost)

      sub in ~w(config credential daemon send-email) and
          not (sub == "config" and (long?.(~w(--get --list --get-all)) or short?.("l") or first in ~w(get list))) ->
        ask("it changes how Git works")

      sub in ~w(rebase bisect) and (long?.(~w(--exec)) or short?.("x") or first == "run") ->
        ask("it runs other commands")

      sub in ~w(difftool mergetool) or long?.(~w(--upload-pack --receive-pack --extcmd --output --open-files-in-pager)) or
          (sub == "grep" and short?.("O")) ->
        ask("it runs other commands or writes over a file")

      true ->
        :ok
    end
  end

  ## Files

  @nowhere ~w(/dev/null /dev/stdout /dev/stderr /dev/tty)

  defp written(%{text: t, sure: true, glob: false}, _, _) when t in @nowhere, do: :ok

  defp written(%{text: t, sure: true, glob: false}, how, folders) do
    cond do
      why = file(t) -> ask("it changes a file, and #{why}")
      t =~ ~r{\A/dev/} -> ask("it writes to a device")
      how == :more -> :ok
      Enum.any?(folders, &(there?(at(t, &1)) and not temporary?(at(t, &1)))) -> ask("it writes over #{t}")
      true -> :ok
    end
  end

  defp written(_, _, _), do: ask("which file it writes over is only known once it runs")

  # A file put somewhere, over one that's there or into a folder with one of that name.
  defp placed(from, %{text: t, sure: true, glob: false} = to, folders) do
    places = Enum.map(folders, &at(t, &1))

    cond do
      t in @nowhere or t =~ @starts ->
        written(%{to | text: if(t in @nowhere, do: "/dev/x", else: t)}, :over, folders)

      t =~ ~r/\A[\w.@-]+:/ ->
        ask("it sends files to another computer")

      Enum.all?(places, &(&1 != nil and not File.exists?(&1))) ->
        :ok

      not from.sure or from.glob ->
        ask("which files it writes over is only known once it runs")

      Enum.any?(
        places,
        &(there?(&1) or there?(within(&1, from.text)) or
              folder?(within(&1, from.text)))
      ) ->
        ask("it writes over #{t}")

      true ->
        :ok
    end
  end

  defp placed(_, _, _), do: ask("which files it writes over is only known once it runs")

  # A file in /tmp isn't kept by anyone. A link there may be to one that is.
  defp temporary?(nil), do: false

  defp temporary?(path),
    do: String.starts_with?(path, ["/tmp/", "/private/tmp/"]) and match?({:ok, %{type: :regular}}, File.lstat(path))

  # Not knowing the folder is the same as it being there.
  defp there?(nil), do: true
  defp there?(path), do: File.exists?(path) and not File.dir?(path)
  defp within(folder, file), do: Path.join(folder, Path.basename(file))
  defp folder?(nil), do: true
  defp folder?(path), do: File.dir?(path)

  defp at("~" <> _ = path, _), do: Path.expand(path)
  defp at("/" <> _ = path, _), do: Path.expand(path)
  defp at(_, nil), do: nil
  defp at(path, folder), do: Path.expand(path, folder)

  # `.e*` and `{.env,x}` may be .env too.
  defp secret(%{text: t, glob: glob}) do
    hidden? = glob and t |> String.split(~r/[{},]/) |> Enum.any?(&(&1 =~ @secrets or &1 =~ ~r{(?:\A|/)\.[A-Za-z]*[*?\[][^/]*\z}))
    if hidden? or t =~ @secrets or t =~ @secret_name, do: ask("it reads what may be a key or password")
  end
end
