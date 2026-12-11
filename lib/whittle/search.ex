defmodule Whittle.Search do
  @moduledoc """
  Searches GitHub for what a request describes. A model picks what to look for,
  such as pull requests. The words then narrow it: whose, where, in what state
  and since when. These combine, so one command answers a great many questions.
  """
  alias Whittle.Repos

  @kinds ~w(prs issues commits repos)
  @counting ~r/\b(number of|how many|count|total|amount of)\b/i
  @owner ~r/\A[A-Za-z0-9][A-Za-z0-9-]{0,38}\z/
  @not_owners ~w(the my our an a any this that your github of in for which each every one no)

  def kinds, do: @kinds
  def counting?(request), do: request =~ @counting

  @doc "The command to run, the one that counts, and what it finds in words."
  def build(kind, request, run, opts \\ []) do
    where = where(request, run, opts[:repo])
    who = if kind == "repos", do: nil, else: who(kind, request)
    # Everything on GitHub is never what's meant.
    {who, where} = if who == nil and where == nil, do: default(kind, run), else: {who, where}

    f = %{
      who: who,
      where: where,
      state: state(kind, request),
      draft: kind == "prs" and request =~ ~r/\bdrafts?\b/i,
      since: since(request, opts[:today] || Date.utc_today())
    }

    %{run: list(kind, f), count: count(kind, f), says: says(kind, f)}
  end

  ## What's asked for

  defp who(kind, request) do
    cond do
      kind == "prs" and
          request =~
            ~r/\b(my review|me to review|(i|should|to|need to|must) review|reviews?\b.*\b(me|mine)|waiting (on|for) me|reviews waiting)\b/i ->
        :review

      kind != "commits" and request =~ ~r/\bassigned\b/i ->
        :assigned

      kind != "commits" and request =~ ~r/\bmention(s|ed|ing)?\b/i ->
        :mentions

      request =~ ~r/\b(i|i've|my|mine|me|myself)\b/i ->
        :author

      true ->
        nil
    end
  end

  defp where(request, run, repo) do
    said = Regex.run(~r{(?<![\w/.])([A-Za-z0-9][\w-]*/[\w.-]*\w)(?![\w/])}, request)
    by_name = Regex.run(~r/([A-Za-z0-9-]+)(?:'s)?\s+(?:github\s+)?(?:orgs?|organi[sz]ations?)\b/i, request)
    named = by_name && Enum.at(by_name, 1)

    cond do
      repo -> {:repo, repo}
      said -> {:repo, Enum.at(said, 1)}
      named && named =~ @owner && String.downcase(named) not in @not_owners -> {:owner, named}
      true -> known(request, run)
    end
  end

  # Often an organisation and its main repository share a name. The organisation
  # is meant, unless it says "repo".
  defp known(request, run) do
    words = Regex.scan(~r/[a-z0-9-]+/, String.downcase(request)) |> List.flatten()
    owner = Enum.find(owners(run), &(String.downcase(&1) in words))

    if owner && not (request =~ ~r/\brepo(sitory)?\b/i) do
      {:owner, owner}
    else
      with [{_, path}] <- Repos.named(Repos.all(run), request), slug when slug != nil <- Repos.slug(path, run) do
        {:repo, slug}
      else
        _ -> owner && {:owner, owner}
      end
    end
  end

  defp owners(run) do
    case run.("gh", ["api", "user/orgs", "--jq", ".[].login"]) do
      {out, 0} -> out |> String.split("\n", trim: true) |> Enum.filter(&(&1 =~ @owner))
      _ -> []
    end
  end

  # Where it was started from, or else your own.
  defp default("repos", _), do: {nil, nil}

  defp default(_, run) do
    here = Repos.here(run)

    case here && Repos.slug(here, run) do
      nil -> {:author, nil}
      slug -> {nil, {:repo, slug}}
    end
  end

  defp state(kind, request) when kind in ["prs", "issues"] do
    cond do
      kind == "prs" and request =~ ~r/\bmerged?\b|\bshipped\b/i -> :merged
      request =~ ~r/\b(closed?|done|finished|fixed)\b/i -> :closed
      request =~ ~r/\b(all|any|ever)\b/i and not (request =~ ~r/\bopen/i) -> nil
      true -> :open
    end
  end

  defp state(_, _), do: nil

  defp since(request, today) do
    cond do
      request =~ ~r/\btoday\b/i -> today
      request =~ ~r/\byesterday\b/i -> Date.add(today, -1)
      request =~ ~r/\bthis week\b/i -> Date.beginning_of_week(today)
      request =~ ~r/\b(last|past) (week|7 days)\b/i -> Date.add(today, -7)
      request =~ ~r/\bthis month\b/i -> Date.beginning_of_month(today)
      request =~ ~r/\b(last|past) (month|30 days)\b/i -> Date.add(today, -30)
      request =~ ~r/\bthis year\b/i -> Date.new!(today.year, 1, 1)
      true -> nil
    end
  end

  ## The commands

  defp list("repos", f) do
    owner =
      with(
        {kind, name} <- f.where,
        do: if(kind == :owner, do: [name], else: [name |> String.split("/") |> hd()]),
        else: (_ -> [])
      )

    ["gh", "repo", "list"] ++
      owner ++ ["--no-archived", "-L", "100", "--json", "nameWithOwner,description,visibility,updatedAt,url"]
  end

  defp list("commits", f) do
    ["gh", "search", "commits"] ++
      flags("commits", f) ++ ["--sort=author-date", "-L", "100", "--json", "commit,repository,sha,url"]
  end

  defp list(kind, f) do
    fields =
      if kind == "prs",
        do: "repository,number,title,author,isDraft,updatedAt,url",
        else: "repository,number,title,author,updatedAt,url"

    ["gh", "search", kind] ++ flags(kind, f) ++ ["--sort=updated", "-L", "100", "--json", fields]
  end

  defp flags(kind, f) do
    who = %{author: "--author=@me", assigned: "--assignee=@me", mentions: "--mentions=@me", review: "--review-requested=@me"}
    where = with({kind, name} <- f.where, do: "--#{kind}=#{name}", else: (_ -> nil))
    state = %{open: "--state=open", closed: "--state=closed", merged: "--merged"}
    since = f.since && "--#{since_flag(kind, f.state)}=>=#{f.since}"
    Enum.reject([who[f.who], where, state[f.state], if(f.draft, do: "--draft"), since], &is_nil/1)
  end

  defp since_flag("commits", _), do: "author-date"
  defp since_flag(_, :merged), do: "merged-at"
  defp since_flag(_, :closed), do: "closed"
  defp since_flag(_, _), do: "created"

  # A list stops at a hundred. This is the real number.
  defp count("repos", _), do: nil

  defp count(kind, f) do
    who = %{author: "author:@me", assigned: "assignee:@me", mentions: "mentions:@me", review: "review-requested:@me"}
    where = with({kind, name} <- f.where, do: "#{if kind == :owner, do: "org", else: "repo"}:#{name}", else: (_ -> nil))
    state = %{open: "is:open", closed: "is:closed", merged: "is:merged"}

    word =
      %{"author-date" => "author-date", "merged-at" => "merged", "closed" => "closed", "created" => "created"}[
        since_flag(kind, f.state)
      ]

    type = %{"prs" => "is:pr", "issues" => "is:issue", "commits" => nil}[kind]

    q =
      [type, state[f.state], if(f.draft, do: "draft:true"), who[f.who], where, f.since && "#{word}:>=#{f.since}"]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")

    [
      "gh",
      "api",
      "-X",
      "GET",
      if(kind == "commits", do: "search/commits", else: "search/issues"),
      "-f",
      "q=#{q}",
      "-f",
      "per_page=1",
      "--jq",
      ".total_count"
    ]
  end

  defp says(kind, f) do
    what = %{"prs" => "pull requests", "issues" => "issues", "commits" => "commits", "repos" => "repositories"}[kind]
    who = %{author: "by you", assigned: "assigned to you", mentions: "mentioning you", review: "waiting for your review"}[f.who]
    where = with({_, name} <- f.where, do: "in #{name}", else: (_ -> nil))

    [f.state, if(f.draft, do: "draft"), what, who, where, f.since && "since #{f.since.day} #{Calendar.strftime(f.since, "%b")}"]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
    |> then(&(String.upcase(String.first(&1)) <> String.slice(&1, 1..-1//1)))
  end
end
