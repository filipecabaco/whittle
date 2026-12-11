defmodule Whittle.CSS do
  @moduledoc "Puts a look on a React component without touching what it does."

  # What could fetch something, or stop being only a look.
  @never ~r/`|\$\{|\\|<|@import|url\(|image-set\(|expression\(|javascript:/i

  @doc "An answer with some CSS a model wrote put around its component, or why not."
  def on(answer, reply) do
    with {:ok, css} <- css(reply) do
      wrap(answer, """
      .look {
        max-width: 640px;
        box-sizing: border-box;
        padding: 16px;
        font: 15px/1.5 system-ui, sans-serif;
        color: #111827;
      #{css |> String.split("\n") |> Enum.map_join("\n", &"  #{&1}")}
      }
      """)
    end
  end

  @doc "The same, with one of Whittle's looks."
  def look(answer, name \\ nil), do: with({:ok, css} <- Whittle.Look.css(name), do: wrap(answer, css))

  @doc "Whether it's only a look, and fetches nothing."
  def safe?(css), do: not (css =~ @never)

  defp wrap(answer, css) do
    with {:ok, code} <- code(answer), {:ok, name, code} <- bare(code) do
      {:ok,
       """
       ```jsx
       #{String.trim(code)}

       // How it looks. Change it here, or move it to a file of its own.
       const look = `
       #{String.trim(css)}
       `;

       export default function Styled(props) {
         return (
           <div className="look">
             <style>{look}</style>
             <#{name} {...props} />
           </div>
         );
       }
       ```
       """}
    end
  end

  defp code(answer),
    do: with(nil <- Whittle.Lab.code(answer), do: {:error, "There's no component to style."}, else: (c -> {:ok, c}))

  defp css(reply) do
    text =
      case Regex.run(~r/```\w*\n(.*?)(?:```|\z)/s, reply) do
        [_, text] -> text
        nil -> reply
      end

    text = text |> String.replace(~r{/\*.*?\*/}s, "") |> String.trim()
    count = fn c -> text |> String.graphemes() |> Enum.count(&(&1 == c)) end

    cond do
      text =~ @never -> {:error, "It must only be CSS, with no @import, url(), backticks or HTML."}
      count.("{") == 0 or count.("{") != count.("}") or early?(text) -> {:error, "The CSS isn't finished. Every { needs a }."}
      true -> {:ok, text}
    end
  end

  # A } before its { would end what keeps it to this component.
  defp early?(text) do
    text
    |> String.graphemes()
    |> Enum.reduce_while(0, fn
      "{", n -> {:cont, n + 1}
      "}", 0 -> {:halt, :early}
      "}", n -> {:cont, n - 1}
      _, n -> {:cont, n}
    end) == :early
  end

  # The component, no longer what the file gives out.
  defp bare(code) do
    taken? = code =~ ~r/\b(look|Styled)\b/

    cond do
      taken? ->
        {:error, "It already has a look."}

      m = Regex.run(~r/export\s+default\s+(?:async\s+)?(?:function|class)\s+([A-Z]\w*)/, code) ->
        {:ok, Enum.at(m, 1), String.replace(code, ~r/export\s+default\s+/, "", global: false)}

      m = Regex.run(~r/^\s*export\s+default\s+([A-Z]\w*)\s*;?\s*$/m, code) ->
        {:ok, Enum.at(m, 1), String.replace(code, ~r/^\s*export\s+default\s+[A-Z]\w*\s*;?\s*$/m, "", global: false)}

      m = Regex.run(~r/export\s*\{\s*([A-Z]\w*)\s+as\s+default\s*\}\s*;?/, code) ->
        {:ok, Enum.at(m, 1), String.replace(code, hd(m), "")}

      true ->
        {:error, "It has no default export."}
    end
  end
end
