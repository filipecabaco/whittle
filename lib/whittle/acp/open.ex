defmodule Whittle.ACP.Open do
  @moduledoc """
  "open the report", "show me the page", "open docs/plan.pdf": which file that
  is, with no model, when all that's asked is to open one.

  It's the one they name, or else the last page, PDF or picture written or named
  in an answer in this chat. When that isn't one file for sure, or anything more
  is asked, it's nil, and the request goes on as any other. Only pages, PDFs and
  pictures are opened: opening a script or an app can run it.

  `Whittle.ACP.Answer.open/3` opens it, as the large model's `run_command` would.
  """

  @page ~w(html htm)
  @picture ~w(png jpg jpeg gif webp svg)
  @kinds @page ++ @picture ++ ["pdf"]
  @ending "\\.(?:#{Enum.join(@kinds, "|")})"
  # A file's name in quotes, which may have spaces, or on its own.
  @path ~r/[`"“]([^`"“”\n]{1,300}#{@ending})[`"”]|(?<![\w.\/~-])((?:~?\/|\.{1,2}\/)?[\p{L}\p{N}_][\p{L}\p{N}_.@+\/-]*#{@ending})(?![\w\/-]|\.\w)/ui
  # Stands for the file they named, once it's taken out of what they said.
  @named "thisfile"

  @it "(?:it|this|that|#{@named})"
  @any "(?:report|file|document|doc|dashboard|chart|diagram)"
  @pages "(?:html(?: (?:page|file|report|version))?|(?:web ?)?page|website|site)"
  @pictures "(?:picture|image|screenshot|photo)"
  @pdfs "(?:pdf(?: (?:file|report|version))?)"
  @noun "(?:#{@pages}|#{@pdfs}|#{@pictures}|#{@any})"

  @first ~r/\A(?:(?:please|can you|could you|would you|will you|hey|hi|ok|okay|great|nice|perfect|cool|thanks|good|now|and|then|so|just|go ahead and|(?:when|once|after) (?:you're |you are |it's |it is |that's |that is |you |all |everything's )?(?:done|finished|ready|finish)(?: with (?:it|that|this))?|after that|afterwards) )+/
  @verb "(?:open(?: up)?|pop open|pull up|bring up|show(?: me| us)?|display|preview|view|let(?: me|'s) (?:see|view|preview|open|look at|have a look at|take a look at)|(?:i want to|i'd like to|i wanna) (?:see|view|open|look at)|have a look at)"
  @for_what "(?:for (?:me|us) )?(?:to|so (?:that )?(?:i|we) can) (?:review|check|see|read|view|look at|have a look(?: at)?|take a look(?: at)?|go over|look over)(?: (?:it|this|that|them|everything|the results?|(?:what|where) (?:we|you|i)(?:'ve| have| are)?(?: (?:got|made|done|built|did|at))?(?: so far)?))?"
  @last ~r/(?: (?:please|now|again|thanks|thank you|for me|for us|here|up|too|when (?:you're |it's )?(?:done|ready|finished)|once (?:you're |it's )?(?:done|ready|finished)|(?:in|with|on) (?:the |my |a )?(?:default )?(?:web )?browser|#{@for_what}))+\z/

  @doc """
  The file `request` asks to have opened, as a full path, or nil. `turns` are the
  chat's, oldest first, each a list of messages, and `cwd` the folder it's in.
  """
  def file(request, turns, cwd) do
    with {:ok, wanted} <- asked(request) do
      case wanted do
        %{file: file} when is_binary(file) -> full(file, cwd)
        wanted -> latest(turns, wanted, cwd)
      end
    end
  end

  @doc """
  What's asked to be opened, when that's all that's asked: `{:ok, %{file:, endings:, words:}}`,
  the file named, or nil with the endings it may have and the words that say which. Nil otherwise.
  """
  def asked(request) do
    named = Regex.scan(@path, request, capture: :all_but_first) |> Enum.map(&List.last/1)
    said = @path |> Regex.replace(request, @named) |> plain()
    said = Regex.replace(@last, Regex.replace(@first, said, ""), "")
    # "as an HTML page" is what it's opened as when it's one already, and asks for another when it isn't.
    {said, as} = as(said)

    with [_, words, noun] <-
           Regex.run(~r/\A#{@verb} (?:(?:the|my|our|your|that|this) )?((?:[\p{L}\p{N}-]+ ){0,3}?)(#{@it}|#{@noun})\z/u, said),
         endings = endings(noun),
         endings = if(as, do: Enum.filter(endings, &(&1 in as)), else: endings),
         true <- endings != [] do
      words =
        words
        |> String.split()
        |> Enum.reject(&(&1 in ~w(new newest latest last final finished generated resulting same html web)))

      case {named, noun == @named} do
        {[file], _} -> if ending(file) in endings, do: {:ok, %{file: file, endings: endings, words: []}}
        {[], false} when words == [] or noun not in ~w(it this that) -> {:ok, %{file: nil, endings: endings, words: words}}
        _ -> nil
      end
    else
      _ -> nil
    end
  end

  defp plain(text) do
    text
    |> String.downcase()
    |> String.replace("’", "'")
    |> String.replace(~r/[^\p{L}\p{N}\s'-]/u, " ")
    |> String.split()
    |> Enum.join(" ")
  end

  defp as(said) do
    case Regex.run(~r/\A(.+) as (?:an? |the )?(#{@pages}|#{@pdfs}|#{@pictures})\z/, said) do
      [_, said, as] -> {Regex.replace(@last, said, ""), endings(as)}
      _ -> {said, nil}
    end
  end

  defp endings(noun) do
    cond do
      noun =~ ~r/\A#{@pages}\z/ -> @page
      noun =~ ~r/\A#{@pdfs}\z/ -> ["pdf"]
      noun =~ ~r/\A#{@pictures}\z/ -> @picture
      true -> @kinds
    end
  end

  # From the last turn that has any that would do. More than one, and it isn't known which is meant.
  defp latest(turns, wanted, cwd) do
    turns
    |> Enum.reverse()
    |> Enum.find_value(fn turn ->
      case for(f <- files(turn, cwd), ending(f) in wanted.endings, said?(f, wanted.words), do: f) do
        [] -> nil
        files -> files
      end
    end)
    |> case do
      [file] -> file
      _ -> nil
    end
  end

  # "the projects page" is projects.html: each word is in the file's name.
  defp said?(file, words) do
    name = file |> Path.basename() |> Path.rootname() |> String.downcase()
    Enum.all?(words, &String.contains?(name, &1))
  end

  # What a turn wrote, and what its answers name. Not what its commands printed, which can be any file.
  defp files(turn, cwd) do
    found =
      for %{} = m <- List.wrap(turn), (m[:role] || m["role"]) == "assistant", file <- written(m) ++ named(m), do: file

    full = found |> Enum.map(&full(&1, cwd)) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    # `index.html`, said of site/index.html, is the same file.
    Enum.reject(full, fn f ->
      Path.dirname(f) == cwd and Path.basename(f) in found and
        Enum.any?(full, &(&1 != f and Path.basename(&1) == Path.basename(f)))
    end)
  end

  defp written(m) do
    for call <- m[:tool_calls] || m["tool_calls"] || [],
        f = call[:function] || call["function"] || %{},
        (f[:name] || f["name"]) in ~w(write_file edit_file),
        {:ok, %{"path" => path}} when is_binary(path) <- [JSON.decode(f[:arguments] || f["arguments"] || "")],
        ending(path) in @kinds,
        do: path
  end

  defp named(m) do
    case m[:content] || m["content"] do
      text when is_binary(text) ->
        # An address isn't a file here.
        text = Regex.replace(~r{\b[a-z][a-z0-9+.-]*://[^\s)`"]+}i, text, " ")
        Regex.scan(@path, text, capture: :all_but_first) |> Enum.map(&List.last/1)

      _ ->
        []
    end
  end

  defp full("~/" <> rest, _), do: Path.expand(rest, System.user_home!())
  defp full(path, cwd) when is_binary(cwd), do: Path.expand(path, cwd)
  defp full(_, _), do: nil

  @doc "Whether it's a kind of file that's opened: a page, a PDF or a picture."
  def opens?(path), do: ending(path) in @kinds

  defp ending(path), do: path |> Path.extname() |> String.trim_leading(".") |> String.downcase()
end
