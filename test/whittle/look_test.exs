defmodule Whittle.LookTest do
  use ExUnit.Case
  alias Whittle.{CSS, Harness, Look}

  @jsx "```jsx\nexport default function App() { return <button>Go</button>; }\n```"

  test "each has rules, and CSS that's only CSS" do
    assert length(Look.names()) > 8

    for name <- Look.names() do
      assert Look.rules(name) =~ ~r/\A# #{name}\n\n\S.*\n\n- /
      assert {:ok, css} = Look.css(name)
      assert CSS.safe?(css)
      # One that isn't set anywhere would be nothing at all.
      for [_, used] <- Regex.scan(~r/var\(--([\w-]+)\)/, css), do: assert(css =~ "--#{used}:", "#{name} has no --#{used}")
      assert length(String.split(css, "{")) == length(String.split(css, "}"))
    end
  end

  test "the one a request asks for" do
    for {said, name} <- [
          {"a login form in the Supabase style", "supabase"},
          {"a timer that looks like Linear", "linear"},
          {"Vercel-style pricing table", "vercel"},
          {"a todo list with vitro's look", "vitro"},
          {"a cursor that follows the mouse", nil},
          {"a plain list", nil}
        ],
        do: assert(Look.named(said) == name)
  end

  test "agents can ask for the rules" do
    assert Look.asked("looks") =~ "linear: Like Linear's"
    assert Look.asked("look vercel") =~ "# vercel"
    assert Look.asked("design rules for raycast") =~ "# raycast"
    assert Look.asked("look at my containers") == nil
    assert Look.asked("look nowhere") == nil
  end

  test "a model's finished in the look it's asked for, or its own" do
    h = %{hint: nil, check: ["code"], tries: 0, finish: [%{say: nil, check: [], add: "look", look: "vitro"}]}
    ask = fn _, _ -> {:ok, @jsx} end
    assert {:ok, text, %{finished: 1}} = Harness.run(h, "a button", ask)
    assert text =~ "Space Mono"
    assert {:ok, text, _} = Harness.run(h, "a button, in the cursor style", ask)
    assert text =~ "CursorGothic"
    refute text =~ "Space Mono"
    assert Harness.wrong(%{"finish" => [%{"add" => "look", "look" => "linear"}]}, "writer") == nil
    assert Harness.wrong(%{"finish" => [%{"add" => "look", "look" => "../x"}]}, "writer") != nil
  end

  test "one of your own, if it's only CSS" do
    dir = Path.join(System.tmp_dir!(), "look test #{System.unique_integer([:positive])}")
    old = System.get_env("WHITTLE_HOME")
    System.put_env("WHITTLE_HOME", dir)

    on_exit(fn ->
      if old, do: System.put_env("WHITTLE_HOME", old), else: System.delete_env("WHITTLE_HOME")
      File.rm_rf!(dir)
    end)

    for {name, css} <- [{"mine", ".look { --pad: 1px; }"}, {"bad", ".look { background: url(http://x); }"}] do
      File.mkdir_p!(Path.join(dir, "looks/#{name}"))
      File.write!(Path.join(dir, "looks/#{name}/look.css"), css)
    end

    assert {:ok, css} = Look.css("mine")
    assert css =~ "--pad: 1px"
    assert {:error, _} = Look.css("bad")
    assert {:error, _} = Look.css("../../etc")
  end
end
