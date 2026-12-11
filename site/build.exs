# Builds the website into docs/, from the models Whittle comes with and the
# index of shared ones. Run from the repository: mix run --no-start site/build.exs
#
# Only what's built in is shown, so nobody's own models end up on it.
home = Path.join(System.tmp_dir!(), "whittle_site_#{System.unique_integer([:positive])}")
File.mkdir_p!(home)
System.put_env("WHITTLE_HOME", home)

defmodule Site do
  def h(nil), do: ""
  def h(text), do: text |> to_string() |> Plug.HTML.html_escape()

  # Scores from tasks someone else wrote, and the rest.
  @blind ~w(elixir react rust sql typescript)
  def blind?(name), do: name in @blind

  def needs("none"), do: "No model"
  def needs(size), do: size |> String.capitalize()
end

groups = Whittle.Decide.all()
{:ok, shared} = Whittle.Index.parse(File.read!("docs/index.json"))
count = groups |> Enum.flat_map(& &1.models) |> length()

html =
  EEx.eval_file("site/index.html.eex",
    assigns: [groups: groups, shared: shared, count: count, shared_json: shared |> JSON.encode!() |> String.replace("<", "\\u003c")],
    engine: EEx.SmartEngine
  )

File.write!("docs/index.html", html)
File.cp!("site/style.css", "docs/style.css")
File.cp!("site/app.js", "docs/app.js")
# GitHub Pages shouldn't run it through Jekyll.
File.write!("docs/.nojekyll", "")
File.rm_rf!(home)
IO.puts("Built docs/index.html: #{count} models, #{length(shared)} shared.")
