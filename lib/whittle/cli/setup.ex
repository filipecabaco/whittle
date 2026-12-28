defmodule Whittle.CLI.Setup do
  @moduledoc "`whittle setup` and `whittle check`."
  import Whittle.CLI.Terminal
  alias Whittle.{Decider, Models, Preflight, Setup, Share}

  def run(["check", "--json"]), do: json(Whittle.App.check())

  def run(["check"]) do
    {models, parts} = Enum.split_with(Preflight.parts(), &(&1.id == :models))
    {needed, optional} = Enum.split_with(parts, &(not &1.optional))

    {:ok,
     Enum.join(
       [
         "Models\n" <> Preflight.shown(models),
         "What runs the models\n" <> Preflight.shown(needed),
         "Optional\n" <> Preflight.shown(optional),
         "For heavy work, such as whittle practice and whittle test\n" <> Preflight.shown(Preflight.checks())
       ],
       "\n\n"
     )}
  end

  def run(["setup" | flags]) when flags == [] or hd(flags) |> binary_part(0, 1) == "-" do
    case OptionParser.parse(flags,
           strict: [
             yes: :boolean,
             uv: :boolean,
             tiny: :boolean,
             medium: :boolean,
             memory: :boolean,
             models: :boolean
           ]
         ) do
      # Someone who isn't there can't be asked, so it's no.
      # The starter set is the one choice with an answer that isn't no: Enter takes it, or the names typed.
      {opts, [], []} ->
        Setup.start(
          [
            ask: if(terminal?(), do: &yes?/1, else: fn _ -> false end),
            choose: if(terminal?(), do: &IO.gets/1),
            # The shared adapters' downloads, as a bar on a terminal.
            shared: &Whittle.Progress.on_terminal(fn -> Whittle.Shared.sync(&1) end)
          ] ++ opts
        )

      _ ->
        {:error, "Try: whittle setup --yes"}
    end
  end

  def run(["setup", size]) when size in ["tiny", "medium"], do: Setup.download(size)

  def run(["setup", "memory"]) do
    IO.puts("Downloading #{Whittle.Memory.model()}, #{Setup.size(:memory)}, so memory is searched by meaning too…")
    Setup.download("memory")
  end

  def run(["setup", "decider"]), do: {:error, Decider.removed()}

  # What a lab uses is someone else's, so it's only installed once someone here says so.
  def run(["setup", name]) do
    with {:ok, %{"lab" => _} = model} <- Models.find(name) |> lab_or(name),
         true <- File.exists?(Path.join([model["dir"], "lab", "package.json"])) || :nothing do
      cond do
        not terminal?() ->
          {:error, "Run this in a terminal, so you can say yes: whittle setup #{name}"}

        yes?("Install what #{name}'s lab uses, from its package-lock.json, with npm ci --ignore-scripts? [y/N] ") ->
          Whittle.Progress.on_terminal(fn -> Share.install(name) end)

        true ->
          {:ok, "Nothing was installed."}
      end
    else
      :nothing -> with({:ok, m} <- Models.find(name), do: lab_ready(m))
      error -> error
    end
  end

  def run(["setup" | _]), do: {:error, "Try: whittle setup, or whittle setup tiny, medium or memory"}

  def run([word | _]), do: Whittle.CLI.unknown(word)

  defp lab_or({:ok, %{"lab" => _}} = found, _), do: found
  defp lab_or({:ok, _}, name), do: {:error, "#{name} has no lab. To download a size: whittle setup tiny, or medium"}
  defp lab_or(error, _), do: error

  defp lab_ready(model) do
    case Whittle.Lab.ready(model) do
      {:ok, _} -> {:ok, "#{model["name"]}'s lab is ready."}
      {:unready, why} -> {:error, why}
    end
  end
end
