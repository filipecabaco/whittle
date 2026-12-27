defmodule Whittle.OutputTest do
  use ExUnit.Case, async: true
  alias Whittle.Output

  test "a terminal's own codes are taken out, and the text, its lines and tabs stay" do
    assert Output.plain("\e[1;32mok\e[0m\tdone\n\e[?25l\e]8;;https://example.com\e\\here\e]8;;\a\a") == "ok\tdone\nhere"
    assert Output.plain("é [32m stays, as it's text") == "é [32m stays, as it's text"
    assert Output.plain(<<"a", 255>>) == "a\uFFFD"
  end

  test "what a model's command printed has none" do
    assert Output.tidy("\e[31mfailed\e[0m", "gh", %{}, "ci runs") == "failed"
  end
end
