defmodule Whittle.Setup do
  @moduledoc """
  Sets up what runs the small models: uv, MLX through Whittle's own Python, and
  the models they're made from. `start/1` is the first run, `whittle setup`. It
  says what's missing and how big it is, asks before each download, and ends
  with things to try. Nothing is installed outside `~/.whittle`.
  """
  alias Whittle.{Engine, Models, Preflight, Teacher}

  @sizes %{uv: "about 20 MB", mlx: "about 400 MB", tiny: "about 1.7 GB", medium: "about 3 GB"}

  # A large model setup can offer, if it's already downloaded. It downloads none.
  @large "mlx-community/Qwen3.5-9B-MLX-4bit"

  # Why a size is worth the download.
  @for %{
    tiny: "The mac, docker and k8s models use it to pick a command.",
    medium: "The to-json, plain and triage models use it."
  }

  @doc "How big a download is: `:uv`, `:mlx`, `:tiny` or `:medium`."
  def size(what), do: @sizes[what]

  @doc "Where uv is: on PATH, or Whittle's own. Nil if neither."
  def uv(find \\ &System.find_executable/1) do
    own = Path.join(bin(), "uv")
    find.("uv") || if File.exists?(own), do: own
  end

  # Its python links to one of uv's, which Whittle can't see from inside its sandbox.
  def mlx?, do: match?({:ok, _}, File.lstat(Path.join(worker(), ".venv/bin/python")))

  def downloaded?(size), do: File.read(marker(size)) == {:ok, Models.base(%{"size" => size})}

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
    File.mkdir_p!(worker())

    for f <- ["worker.py", "pyproject.toml", "uv.lock"],
        do: File.cp!(Path.join([Models.priv(), "worker", f]), Path.join(worker(), f))

    case run.(["sync", "--quiet", "--project", worker()]) do
      {_, 0} -> {:ok, "MLX is ready."}
      {out, _} -> {:error, "Couldn't install MLX: #{String.slice(out, 0, 500)}"}
    end
  end

  # What's downloaded can't run anything: it's only numbers and words.
  @doc "Downloads what models of a size are made from."
  def download(size, run \\ &run_uv/1) do
    base = Models.base(%{"size" => size})

    with true <- mlx?() || {:error, "Install MLX first. Run: whittle setup"},
         {_, 0} <- run.(["run", "--quiet", "--project", worker(), "hf", "download", "--quiet", base]) do
      File.write!(marker(size), base)
      {:ok, "#{String.capitalize(size)} models are ready."}
    else
      {:error, _} = error -> error
      {out, _} -> {:error, "Couldn't download it: #{String.slice(out, 0, 500)}"}
    end
  end

  @doc """
  The first run. Options:

    * `:ask`, given a question, says whether it's agreed to. By default nothing is,
      so it never waits for someone who isn't there.
    * `:yes` agrees to everything. `:uv`, `:tiny` and `:medium` say yes or no to one.
    * `:say` prints a line, `:run` runs uv and `:find` finds a program, for tests.
  """
  def start(opts \\ []) do
    say = opts[:say] || (&IO.puts/1)
    run = opts[:run] || (&run_uv/1)
    parts = opts |> Preflight.parts() |> Enum.reject(& &1.optional)
    say.("What runs the models:\n#{Preflight.shown(parts, next: false)}\n")

    # MLX is what was asked for, so it isn't asked again.
    steps = [
      {:uv, uv_question(), fn -> get_uv(run) end},
      {:mlx, nil, fn -> said(say, "Installing MLX, #{size(:mlx)}…", fn -> mlx(run) end) end},
      {:tiny, question(:tiny), fn -> said(say, "Downloading the tiny model…", fn -> download("tiny", run) end) end},
      {:medium, question(:medium), fn -> said(say, "Downloading the medium model…", fn -> download("medium", run) end) end},
      {:large, large_question(), fn -> Teacher.add("qwen", "mlx", model: @large) end},
      {:raycast, "Whittle in Raycast is from an older Whittle. Update it? Raycast asks to import it again. [y/N] ",
       fn -> (opts[:raycast_update] || (&Whittle.Raycast.update/0)).() end}
    ]

    ready = for p <- parts, p.ok, do: p.id

    steps
    |> Enum.reduce_while([], fn {id, question, fun}, skipped ->
      cond do
        id in ready -> {:cont, skipped}
        # Nothing else can be set up without uv.
        :uv in skipped -> {:cont, skipped}
        id == :large and not (Teacher.all() == %{} and mlx?() and cached?(@large)) -> {:cont, skipped}
        id == :raycast and Whittle.Raycast.state() != :stale -> {:cont, skipped}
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

  defp uv_question,
    do: "uv isn't here, and it's what installs MLX. Get it from uv's GitHub releases (#{size(:uv)}) into #{bin()}? [y/N] "

  defp large_question,
    do:
      "#{@large} is already downloaded. Have it be the large model, which takes what no small one does? It runs on MLX, started when it's wanted. [y/N] "

  @doc "Whether a model is in Hugging Face's cache on this Mac."
  def cached?(model) do
    hub = System.get_env("HF_HUB_CACHE") || Path.join(System.get_env("HF_HOME") || Path.expand("~/.cache/huggingface"), "hub")
    File.dir?(Path.join([hub, "models--" <> String.replace(model, "/", "--"), "snapshots"]))
  end

  defp question(size), do: "Download the #{size} model (#{size(size)})? #{@for[size]} [y/N] "

  defp tries(skipped) do
    medium =
      if :medium not in skipped and (downloaded?("medium") or Engine.all()["medium"] != nil),
        do: [~s(whittle run "turn this into json: name Ada, age 36")],
        else: []

    try =
      [
        ~s(whittle run "what time is it in tokyo"),
        ~s(echo '{"users": [{"name": "Ada"}, {"name": "Lin"}]}' | whittle run "how many users" --file -),
        "whittle list"
      ] ++ medium

    later =
      for id <- skipped do
        case id do
          :uv -> "whittle setup --uv, or install uv yourself: https://docs.astral.sh/uv"
          :large -> "whittle large add qwen mlx #{@large}"
          _ -> "whittle setup #{id}"
        end
      end

    Enum.join(
      ["Try these. They work offline:" | Enum.map(try, &"  #{&1}")] ++
        if(later == [], do: [], else: ["", "Not set up yet. When you want it:" | Enum.map(later, &"  #{&1}")]) ++
        [
          "",
          "To see what's set up, and what to run next: whittle check",
          "To have a large model take what no small one does, which is optional, name one you have: whittle large add NAME KIND MODEL",
          "  such as: whittle large add qwen mlx #{@large}"
        ],
      "\n"
    )
  end

  defp worker, do: Path.join(Models.home(), "worker")
  defp bin, do: Path.join(Models.home(), "bin")
  defp marker(size), do: Path.join(worker(), "#{size}.base")
end
