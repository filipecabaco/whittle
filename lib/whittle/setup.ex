defmodule Whittle.Setup do
  @moduledoc """
  Sets up what runs the small models: uv, MLX through Whittle's own Python, and
  the models they're made from. `start/1` is the first run, `whittle setup`. It
  says what's missing and how big it is, asks before each download, and ends
  with things to try. Nothing is installed outside `~/.whittle`.

  Whittle has no small models of its own. Setup offers a starter set, added from
  the index of shared models as `whittle add` adds any. One with a lab, which
  runs code on this Mac, is always asked about on its own, whatever else was agreed.
  The adapters shared with them, and the orchestrator's, come with them (see
  `Whittle.Shared`), so their readers work from the first request.
  """
  alias Whittle.{Capabilities, Decide, Decider, Engine, Memory, Models, Preflight, Share, Teacher}

  @sizes %{uv: "about 20 MB", mlx: "about 400 MB", tiny: "about 1.7 GB", medium: "about 3 GB", memory: "about 350 MB"}

  # A large model setup can offer, if it's already downloaded. It downloads none.
  @large "mlx-community/Qwen3.5-9B-MLX-4bit"

  # What setup offers to add, from the index. Each is a shared model like any other.
  @starter ~w(bluetooth curl docker emoji jq k8s leak-guard mac maths namer plain schedule screen-maker shell-helper timezone to-json triage widget-maker)

  @doc "The starter set: the models setup offers to add."
  def starter, do: @starter

  @doc "Those of the starter set that haven't been added, or of `names`."
  def missing(names \\ @starter), do: names -- Enum.map(Models.all() ++ Models.drafts(), & &1["name"])

  @doc """
  The starter set setup recommends: the one the index of shared models names in
  its `"starter"`, those of it that are listed, or, if it names none or can't be
  read, Whittle's own, `starter/0`. `get` is as `Whittle.Index.all/1` takes it.
  """
  def recommended(get \\ Whittle.Index.getter()) do
    with {:ok, %{starter: [_ | _] = names, models: list}} <- Whittle.Index.everything(get),
         [_ | _] = listed <- Enum.filter(names, fn name -> Enum.any?(list, &(&1["name"] == name)) end) do
      listed
    else
      _ -> @starter
    end
  end

  @doc """
  The models someone chose, from what they typed when offered `names`: all of
  them for Enter or yes, none for no, or else the names they typed, which can
  be any shared model's. `{:ok, names}`, or `{:error, why}` to ask again.
  """
  def chosen(answer, names) when is_binary(answer) do
    case answer |> String.trim() |> String.downcase() do
      yes when yes in ["", "y", "yes"] ->
        {:ok, names}

      no when no in ["n", "no"] ->
        {:ok, []}

      typed ->
        words = typed |> String.split(~r/[\s,]+/, trim: true) |> Enum.uniq()

        case Enum.reject(words, &(&1 =~ ~r/\A[a-z][a-z0-9-]{0,39}\z/)) do
          [] ->
            {:ok, words}

          wrong ->
            {:error, "#{Enum.join(wrong, ", ")} isn't a model's name. Type names such as #{Enum.join(Enum.take(names, 2), " ")}."}
        end
    end
  end

  # Nobody's there to answer.
  def chosen(_, _), do: {:ok, []}

  # Why a size is worth the download.
  @for %{
    tiny: "Most small models use it, such as those that pick a command to run.",
    medium: "Models that write more, such as to-json, plain and triage in the starter set, use it.",
    memory: "It's an embedding model, Qwen3-Embedding 0.6B, so the memory agents share is searched by meaning as well as words."
  }

  @doc "How big a download is: `:uv`, `:mlx`, `:tiny`, `:medium` or `:memory`."
  def size(what), do: @sizes[what]

  @doc "Where uv is: on PATH, or Whittle's own. Nil if neither."
  def uv(find \\ &System.find_executable/1) do
    own = Path.join(bin(), "uv")
    find.("uv") || if File.exists?(own), do: own
  end

  # Its python links to one of uv's, which Whittle can't see from inside its sandbox.
  def mlx?, do: match?({:ok, _}, File.lstat(Path.join(worker(), ".venv/bin/python")))

  @doc "Whether a size's model, or `\"memory\"`'s embedding model, is downloaded."
  def downloaded?(size), do: File.read(marker(size)) == {:ok, base(size)}

  # What's downloaded for each: a size's base, or the memory's embedding model.
  defp base("memory"), do: Memory.model()
  defp base(size), do: Models.base(%{"size" => size})

  @doc "Runs uv, through `priv/uv.sh`, as Whittle's own isn't on PATH."
  def run_uv(args),
    do: System.cmd(Path.join(Models.priv(), "uv.sh"), args, env: [{"WHITTLE_BIN", bin()}], stderr_to_stdout: true)

  @doc "Gets uv from its GitHub releases into `~/.whittle/bin`, checked against its SHA-256."
  def get_uv(run \\ &run_uv/1) do
    case run.(["get"]) do
      {_, 0} -> {:ok, "uv is in #{bin()}, for Whittle's own use."}
      {out, _} -> {:error, "Couldn't get uv: #{String.trim(out)}"}
    end
  end

  @doc "Installs MLX, in Whittle's own Python."
  def mlx(run \\ &run_uv/1) do
    case sync(run) do
      {_, 0} -> {:ok, "MLX is ready."}
      {out, _} -> {:error, "Couldn't install MLX: #{String.slice(out, 0, 500)}"}
    end
  end

  # uv sync removes what it isn't asked for, so the decider is always asked for once it's wanted.
  defp sync(run) do
    File.mkdir_p!(worker())

    for f <- ["worker.py", "pyproject.toml", "uv.lock"],
        do: File.cp!(Path.join([Models.priv(), "worker", f]), Path.join(worker(), f))

    run.(["sync", "--quiet", "--project", worker()] ++ extras())
  end

  @doc """
  What every uv command on Whittle's own Python is given, so none takes away
  what was asked for: the decider's extra, once it's wanted.
  """
  def extras, do: if(Decider.wanted?(), do: ["--extra", "decide"], else: [])

  @doc """
  Sets up the decider: Laya and PyTorch in Whittle's own Python, and Laya's
  English checkpoint, only. See `Whittle.Decider`.
  """
  def decider(run \\ &run_uv/1) do
    Decider.want(true)

    with {_, 0} <- sync(run),
         {_, 0} <- run.(["run", "--quiet", "--project", worker()] ++ extras() ++ Decider.download_args()) do
      Decider.downloaded()
      {:ok, "The decider is set up. To teach it the models you have: whittle decider teach"}
    else
      {out, _} ->
        # Wanted but not installed, every sync would try again, and fail with it.
        unless Decider.installed?(), do: Decider.want(false)
        {:error, "Couldn't set up the decider: #{String.slice(out, 0, 500)}"}
    end
  end

  # What's downloaded can't run anything: it's only numbers and words.
  @doc "Downloads what models of a size are made from, or, for `\"memory\"`, the memory's embedding model."
  def download(size, run \\ &run_uv/1) do
    base = base(size)

    with true <- mlx?() || {:error, "Install MLX first. Run: whittle setup"},
         {_, 0} <- run.(["run", "--quiet", "--project", worker()] ++ extras() ++ ["hf", "download", "--quiet", base]) do
      File.write!(marker(size), base)
      {:ok, ready(size)}
    else
      {:error, _} = error -> error
      {out, _} -> {:error, "Couldn't download it: #{String.slice(out, 0, 500)}"}
    end
  end

  defp ready("memory"), do: "Memory's meaning search is ready."
  defp ready(size), do: "#{String.capitalize(size)} models are ready."

  @doc """
  The first run. Options:

    * `:ask`, given a question, says whether it's agreed to. By default nothing is,
      so it never waits for someone who isn't there.
    * `:yes` agrees to everything but a model's lab and the decider. `:uv`,
      `:tiny`, `:medium`, `:memory`, `:models` and `:decider` say yes or no to one.
    * `:say` prints a line, `:run` runs uv, `:find` finds a program and
      `:fetch` gets a shared model as `Whittle.Share.fetch/1` does, and
      `:shared` the adapters shared with those added, as `Whittle.Shared.sync/1`
      does, for tests.
  """
  def start(opts \\ []) do
    say = opts[:say] || (&IO.puts/1)
    run = opts[:run] || (&run_uv/1)
    parts = opts |> Preflight.parts() |> Enum.reject(&(&1.optional or &1.id == :models))
    say.("What runs the models:\n#{Preflight.shown(parts, next: false)}\n")

    # MLX is what was asked for, so it isn't asked again.
    steps = [
      {:uv, uv_question(), fn -> get_uv(run) end},
      {:mlx, nil, fn -> said(say, "Installing MLX, #{size(:mlx)}…", fn -> mlx(run) end) end},
      {:tiny, question(:tiny), fn -> said(say, "Downloading the tiny model…", fn -> download("tiny", run) end) end},
      {:medium, question(:medium), fn -> said(say, "Downloading the medium model…", fn -> download("medium", run) end) end},
      {:memory, memory_question(),
       fn -> said(say, "Downloading the embedding model, #{size(:memory)}…", fn -> download("memory", run) end) end},
      {:models, nil, nil},
      {:decider, decider_question(), fn -> said(say, "Setting up the decider…", fn -> decider(run) end) end},
      {:large, large_question(), fn -> Teacher.add("qwen", "mlx", model: @large) end}
    ]

    ready = for p <- parts, p.ok, do: p.id

    steps
    |> Enum.reduce_while([], fn {id, question, fun}, skipped ->
      cond do
        id in ready -> {:cont, skipped}
        # Nothing else can be set up without uv.
        :uv in skipped -> {:cont, skipped}
        id == :models -> models(opts, say, skipped)
        id == :large and not (Teacher.all() == %{} and mlx?() and cached?(@large)) -> {:cont, skipped}
        id == :decider and Decider.set_up?() -> {:cont, skipped}
        # It's optional, so it isn't in what was shown as ready.
        id == :memory and downloaded?("memory") -> {:cont, skipped}
        # It's optional, so --yes doesn't download it, and it isn't listed as left to do.
        id == :decider and not decider?(opts, question) -> {:cont, skipped}
        question != nil and not agreed?(opts, id, question) -> {:cont, [id | skipped]}
        true -> with({:ok, done} <- fun.(), do: say.(done)) |> next(skipped)
      end
    end)
    |> case do
      {:error, _} = error -> error
      skipped -> {:ok, tries(Enum.reverse(skipped))}
    end
  end

  defp said(say, line, fun) do
    say.(line)
    fun.()
  end

  defp next({:error, _} = error, _), do: {:halt, error}
  defp next(_, skipped), do: {:cont, skipped}

  defp agreed?(opts, id, question) do
    cond do
      is_boolean(opts[id]) -> opts[id]
      opts[:yes] -> true
      true -> (opts[:ask] || fn _ -> false end).(question) == true
    end
  end

  # Only if it's asked for, or someone here says yes. --yes is for when nobody is.
  defp decider?(opts, question) do
    cond do
      is_boolean(opts[:decider]) -> opts[:decider]
      opts[:yes] -> false
      true -> (opts[:ask] || fn _ -> false end).(question) == true
    end
  end

  # The starter set, as it's recommended, less what's added. Enter takes it, or the names typed instead.
  defp models(opts, say, skipped) do
    case recommended(opts[:get] || Whittle.Index.getter()) |> missing() do
      [] ->
        {:cont, skipped}

      offered ->
        case choose(opts, offered, 3) do
          [] ->
            {:cont, [:models | skipped]}

          names ->
            of = if names == offered, do: "the starter set", else: "the #{length(names)} chosen"
            with({:ok, done} <- add_starter(names, of, opts, say), do: say.(done)) |> next(skipped)
        end
    end
  end

  defp choose(opts, offered, tries) do
    cond do
      is_boolean(opts[:models]) -> if(opts[:models], do: offered, else: [])
      opts[:yes] -> offered
      opts[:choose] && tries > 0 -> chosen_or_again(opts, offered, tries)
      (opts[:ask] || fn _ -> false end).(models_question(offered)) == true -> offered
      true -> []
    end
  end

  defp chosen_or_again(opts, offered, tries) do
    case chosen(opts[:choose].(choose_question(offered)), offered) do
      {:ok, names} ->
        names

      {:error, why} ->
        (opts[:say] || (&IO.puts/1)).(why)
        choose(Keyword.delete(opts, :ask), offered, tries - 1)
    end
  end

  defp models_question(offered) do
    "Whittle has no small models of its own. Add the starter set from the shared index? #{Enum.join(offered, ", ")}. " <>
      "Each is shown as it's added, and one with a lab is asked about on its own. [y/N] "
  end

  defp choose_question(offered) do
    "Whittle has no small models of its own. The starter set it recommends, from the shared index:\n  #{Enum.join(offered, ", ")}\n" <>
      "Press Enter to add them, n for none, or type the names you want instead (whittle search lists them all). " <>
      "Each is shown as it's added, and one with a lab is asked about on its own. [Y/n/names] "
  end

  # Added as whittle add adds any, but for a lab, which is only ever agreed to by someone who's here.
  defp add_starter(names, of, opts, say) do
    fetch = opts[:fetch] || (&Share.fetch/1)
    ask = opts[:ask] || fn _ -> false end

    added =
      for name <- names do
        with {:ok, [model]} <- fetch.(name) || {:error, "Couldn't get #{name}."},
             summary = Share.summary(model),
             true <-
               !model["lab"] ||
                 ask.(
                   "#{summary}\n\n#{model["name"]} has a lab, which runs code on this Mac. Add it, and let its lab run? [y/N] "
                 ) == true ||
                 {:error,
                  "Not added: #{model["name"]} has a lab, which runs code on this Mac. Add it in a terminal: whittle add #{name}"},
             {:ok, message} <- Share.add(model, lab: :agreed) do
          say.("#{summary}\n#{message}")
          name
        else
          {:ok, _} -> say.("Couldn't add #{name}: it's more than one model.")
          {:error, why} -> say.(if(why =~ ~r/\ANot added/, do: why, else: "Couldn't add #{name}: #{why}"))
        end
      end

    done = Enum.filter(added, &is_binary/1)

    # The adapters shared with them, so their readers work from the first request. One that can't be had is said.
    if done != [], do: Enum.each((opts[:shared] || (&Whittle.Shared.sync/1)).(done), say)

    {:ok, "Added #{length(done)} of #{of}."}
  end

  defp decider_question,
    do:
      "Set up the decider? It's Laya, a small decision model that says which helper a request is for, quicker than the 4B model. " <>
        "It downloads #{Decider.sizes()}, then you teach it your models with: whittle decider teach. It's optional. [y/N] "

  defp uv_question,
    do: "uv isn't here, and it's what installs MLX. Get it from uv's GitHub releases (#{size(:uv)}) into #{bin()}? [y/N] "

  defp large_question,
    do:
      "#{@large} is already downloaded. Have it be the large model, which takes what no small one does? It runs on MLX, started when it's wanted. [y/N] "

  @doc "Whether a model is in Hugging Face's cache on this Mac."
  def cached?(model), do: Engine.hub(model) != nil

  defp question(size), do: "Download the #{size} model (#{size(size)})? #{@for[size]} [y/N] "

  defp memory_question,
    do: "Download the embedding model for memory (#{size(:memory)}), #{Memory.model()}? #{@for[:memory]} It's optional. [y/N] "

  # Only what a model that's been added would take.
  defp tries(skipped) do
    medium? = :medium not in skipped and (downloaded?("medium") or Engine.all()["medium"] != nil)
    taken? = fn request -> Decide.pick(request, claim: fn _ -> nil end).model != nil end

    try =
      [
        taken?.("what time is it in tokyo") && ~s(whittle run "what time is it in tokyo"),
        Capabilities.name("jq") &&
          ~s(echo '{"users": [{"name": "Ada"}, {"name": "Lin"}]}' | whittle run "how many users" --file -),
        "whittle list",
        (medium? and taken?.("turn this into json: name Ada, age 36")) && ~s(whittle run "turn this into json: name Ada, age 36")
      ]
      |> Enum.filter(&is_binary/1)

    later =
      for id <- skipped do
        case id do
          :uv -> "whittle setup --uv, or install uv yourself: https://docs.astral.sh/uv"
          :large -> "whittle large add qwen mlx #{@large}"
          :models -> "whittle setup --models, or one at a time: whittle add NAME"
          _ -> "whittle setup #{id}"
        end
      end

    Enum.join(
      (["Try these. They work offline:" | Enum.map(try, &"  #{&1}")] ++
         if(later == [], do: [], else: ["", "Not set up yet. When you want it:" | Enum.map(later, &"  #{&1}")]) ++
         [
           "",
           "To see what's set up, and what to run next: whittle check",
           if(not Decider.set_up?(),
             do:
               "To have Laya, a small decision model, say which model a request is for, which is optional: whittle setup decider"
           ),
           "To have a large model take what no small one does, which is optional, name one you have: whittle large add NAME KIND MODEL",
           "  such as: whittle large add qwen mlx #{@large}"
         ])
      |> Enum.filter(&is_binary/1),
      "\n"
    )
  end

  defp worker, do: Path.join(Models.home(), "worker")
  defp bin, do: Path.join(Models.home(), "bin")
  defp marker(size), do: Path.join(worker(), "#{size}.base")
end
