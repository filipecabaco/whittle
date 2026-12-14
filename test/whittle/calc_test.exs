defmodule Whittle.CalcTest do
  use ExUnit.Case
  alias Whittle.{Calc, Capabilities, Kit, Plainly}

  # bc as a test sees it: what it was given is sent back, and never run.
  defp fake_bc(answer \\ "1") do
    me = self()

    fn program ->
      send(me, {:bc, program})
      {:ok, answer}
    end
  end

  describe "a sum is read into what bc is given" do
    test "with every step in brackets, and as people read it" do
      for {typed, bc, shown} <- [
            {"84.50*1.15/3", "((84.50*1.15)/3)", "84.50 * 1.15 / 3"},
            {"17 * 23", "(17*23)", "17 * 23"},
            {"2*(3+4)", "(2*(3+4))", "2 * (3 + 4)"},
            {"10 - (2 - 3)", "(10-(2-3))", "10 - (2 - 3)"},
            {"(2 + 3) * 4", "((2+3)*4)", "(2 + 3) * 4"},
            {"2^10", "(2^10)", "2^10"},
            {"2^-1", "(2^(-1))", "2^-1"},
            # As people read it, -2^2 is -4, which bc only gives with brackets.
            {"-2^2", "(-(2^2))", "-2^2"},
            {"sqrt(2)", "sqrt(2)", "sqrt(2)"},
            {"pi * 2", "((4*a(1))*2)", "pi * 2"},
            {"log(1000)", "(l(1000)/l(10))", "log(1000)"},
            {"ln(2) + sin(1)", "(l(2)+s(1))", "ln(2) + sin(1)"},
            {"1,000 × 3", "(1000*3)", "1000 * 3"},
            {"9 ÷ 3 − 1", "((9/3)-1)", "9 / 3 - 1"}
          ] do
        assert {:ok, e} = Calc.expression(typed)
        assert {typed, e.bc, e.shown} == {typed, bc, shown}
      end
    end

    test "percentages are plain sums, worked out exactly" do
      for {typed, shown} <- [
            {"15% of 80", "0.15 * 80"},
            {"80 + 15%", "80 * 1.15"},
            {"80 - 20%", "80 * 0.8"},
            {"(84.50 + 15%) / 3", "84.50 * 1.15 / 3"},
            {"200 + 12.5%", "200 * 1.125"},
            {"50 - 150%", "50 * -0.5"},
            {"(10 + 5)% of 80", "(10 + 5) / 100 * 80"}
          ] do
        assert {:ok, e} = Calc.expression(typed)
        assert {typed, e.shown} == {typed, shown}
      end
    end

    test "a number with cents is money" do
      assert {:ok, %{money: true}} = Calc.expression("84.50 / 3")
      assert {:ok, %{money: false}} = Calc.expression("84.5 / 3")
      assert Calc.about_money?("split the bill 3 ways")
      refute Calc.about_money?("how far is 5 miles")
    end
  end

  describe "anything but a plain sum is turned down before bc runs" do
    test "bc's own language, and whatever could reach it" do
      for typed <- [
            "read()",
            "while(1){}",
            "for(i=0;i<10;i++) i",
            "define f(x) { return x }",
            "quit",
            "halt",
            "x = 5",
            "a=1",
            "1;2",
            "1\n2",
            "1\r2",
            "2 + 2 # comment",
            "\"hello\"",
            "'1'",
            "print 1",
            "ibase=16",
            "scale=1000",
            "obase=2",
            "length(1)",
            "e(1)",
            "s(1)",
            "last",
            "1 == 1",
            "1 < 2",
            "!1",
            "1 && 1",
            "a[0]",
            "$(echo 1)",
            "`id`",
            "1 | 2",
            "1 > /tmp/x",
            "2 @ 3",
            "\\",
            "1 ; quit"
          ] do
        assert match?({:error, _}, Calc.evaluate(typed, bc: fake_bc())), "#{inspect(typed)} was taken"
      end

      refute_received {:bc, _}
    end

    test "lookalikes: other scripts' digits and letters, and invisible characters" do
      for typed <- [
            "１+1",
            "1＋1",
            "٣ + 1",
            "sqrt(2)" |> String.replace("q", "ԛ"),
            "2​+2",
            "2 +2",
            "2 ⁺ 2",
            "²+1",
            "3e5",
            "0x10 + 1"
          ] do
        assert match?({:error, _}, Calc.evaluate(typed, bc: fake_bc())), "#{inspect(typed)} was taken"
      end

      refute_received {:bc, _}
    end

    test "what would be too long, or too big, to work out" do
      for typed <- [
            String.duplicate("1+", 200) <> "1",
            String.duplicate("9", 41) <> " + 1",
            "2^99999999",
            "2^10001",
            "99^9999",
            "(2^5000)^3",
            "2^2^2^2^2",
            "exp(100000)",
            "exp(2^20)",
            String.duplicate("(", 30) <> "1" <> String.duplicate(")", 30),
            String.duplicate("-", 150) <> "1",
            "2^0.5",
            "2^(1+1)",
            "1 +",
            "(1 + 2",
            "1 + 2)",
            "sqrt 2",
            "5",
            "(5)",
            "",
            "   "
          ] do
        assert match?({:error, _}, Calc.evaluate(typed, bc: fake_bc())), "#{inspect(String.slice(typed, 0, 40))} was taken"
      end

      refute_received {:bc, _}
    end

    test "what bc is given is checked once more, as only Whittle's own" do
      assert {:error, _} = Calc.bc_run("read()")
      assert {:error, _} = Calc.bc_run("1;quit")
      assert {:error, _} = Calc.bc_run("x=1")
      assert {:error, _} = Calc.bc_run("(1+1)\n(2)")
    end
  end

  describe "rounded to read, with the exact answer kept" do
    test "to 2 places for money, else up to 10, half away from zero" do
      assert Calc.rounded("32.39166666666666666666", 2, true) == "32.39"
      assert Calc.rounded("12", 2, true) == "12.00"
      assert Calc.rounded("0.125", 2, true) == "0.13"
      assert Calc.rounded("-0.125", 2, true) == "-0.13"
      assert Calc.rounded("0.33333333333333333333", 10) == "0.3333333333"
      assert Calc.rounded("0.66666666666666666666", 10) == "0.6666666667"
      assert Calc.rounded("1.5000", 10) == "1.5"
      assert Calc.rounded("9.99999999999", 10) == "10"
      # Too small to see at that many places, it's shown as it is.
      assert Calc.rounded("0.000000000000001", 10) == "0.000000000000001"
    end

    test "the sum is shown with its answer, and what it was before rounding" do
      assert {:ok, r} = Calc.evaluate("84.50*1.15/3", bc: fn _ -> {:ok, "32.39166666666666666666"} end)
      assert Calc.said(r) == "84.50 * 1.15 / 3 = 32.39 (rounded from 32.39166666666666666666)"
      assert {:ok, r} = Calc.evaluate("17*23", bc: fn _ -> {:ok, "391"} end)
      assert Calc.said(r) == "17 * 23 = 391"
    end
  end

  describe "the words of a request" do
    test "plainly say a sum or a conversion" do
      for {request, want} <- [
            {"what's 17*23", {:sum, "17*23"}},
            {"whats 17 times 23?", {:sum, "17 * 23"}},
            {"15% of 80", {:sum, "15% of 80"}},
            {"what is 15 percent of 80", {:sum, "15% of 80"}},
            {"80 plus 15%", {:sum, "80 + 15%"}},
            {"20% off 80", {:sum, "80 - 20%"}},
            {"calculate 12 x 7", {:sum, "12*7"}},
            {"what is 2 to the power of 10", {:sum, "2 ^ 10"}},
            {"5 squared", {:sum, "5^2"}},
            {"square root of 144", {:sum, "sqrt(144)"}},
            {"what's $84.50 / 3", {:sum, "84.50 / 3"}},
            {"1,250 x 12", {:sum, "1,250*12"}},
            {"convert 5 miles to km", {:convert, "5", "miles", "km"}},
            {"98.6 fahrenheit in celsius", {:convert, "98.6", "fahrenheit", "celsius"}},
            {"how many ounces in 3 pounds", {:convert, "3", "pounds", "ounces"}},
            {"100 km/h in mph", {:convert, "100", "km/h", "mph"}},
            {"-40 c to f", {:convert, "-40", "c", "f"}}
          ],
          do: assert({request, Calc.read(request)} == {request, want})
    end

    test "say nothing for anything else" do
      for request <- [
            "what time is it in tokyo",
            "3pm london in new york",
            "how many hours until 9am in tokyo",
            "set the volume to 50",
            "split a 84.50 bill between 3 people with 15% tip",
            "my battery is at 40%, how long at 10% an hour",
            "what's 2024",
            "convert 5 parsecs to km",
            "read() + 1",
            "what is 1;quit"
          ],
          do: assert({request, Calc.read(request)} == {request, nil})
    end

    test "{sum} in a model's route is a sum the words settle" do
      rules = [[["what is", "whats", "calculate"], ["{sum}"]], [["convert", "to", "in"], ["{sum}"]]]
      assert Plainly.wrong(rules) == nil
      assert Plainly.find("what's 17*23", [{"maths", rules}]) == "maths"
      assert Plainly.find("convert 5 miles to km", [{"maths", rules}]) == "maths"
      assert Plainly.find("what is the time in tokyo", [{"maths", rules}]) == nil
      assert Plainly.said(%{"route" => %{"plainly" => rules}}) =~ "a sum or a conversion"
      # Alone, it says too little.
      assert Plainly.wrong([[["{sum}"]]]) =~ "single word"
    end
  end

  describe "what a model read" do
    test "is taken only with the request's own numbers" do
      request = "split a 84.50 bill between three people with 15% tip"

      assert {:ok, %{sum: %{shown: "84.50 * 1.15 / 3", money: true}}} =
               Calc.planned("calculate", %{"sum" => "(84.50 + 15%) / 3"}, request, nil)

      # 1.15 is worked out, so it isn't the model's to say.
      assert {:error, _} = Calc.planned("calculate", %{"sum" => "84.50 * 1.15 / 3"}, request, nil)
      assert {:error, _} = Calc.planned("calculate", %{"sum" => "84.15 / 3"}, request, nil)
      assert {:error, _} = Calc.planned("calculate", %{"sum" => "(84.50 + 15%) / 4"}, request, nil)
      assert {:error, _} = Calc.planned("calculate", %{"sum" => "32.39"}, request, nil)
      assert {:error, _} = Calc.planned("calculate", %{"sum" => "read()"}, request, nil)
      assert {:error, _} = Calc.planned("calculate", %{"sum" => "84.50 / 3", "more" => 1}, request, nil)
      assert {:error, _} = Calc.planned("calculate", %{"unknown" => true}, request, nil)
    end

    test "numbers in words, and functions the request asks for" do
      assert Calc.grounded?("250 / 2", "half of 250")
      assert Calc.grounded?("3 * 12", "three boxes of 12 eggs")
      assert Calc.grounded?("sqrt(81)", "the square root of 81")
      refute Calc.grounded?("sqrt(81)", "what's 81")
      assert Calc.grounded?("40 / 10", "my battery is at 40%, how long at 10% an hour")
      assert Calc.grounded?("1250 * 12", "1,250 x 12")
      refute Calc.grounded?("40 / 7", "my battery is at 40%, how long at 10% an hour")
    end

    test "a conversion, with units the request names" do
      request = "how many km is a 10 mile run"

      assert {:ok, %{convert: {"10", "miles", "km"}}} =
               Calc.planned("convert", %{"convert" => 10, "from" => "miles", "to" => "km"}, request, nil)

      assert {:error, _} = Calc.planned("convert", %{"convert" => 12, "from" => "miles", "to" => "km"}, request, nil)
      assert {:error, _} = Calc.planned("convert", %{"convert" => 10, "from" => "miles", "to" => "feet"}, request, nil)
      assert {:error, _} = Calc.planned("convert", %{"convert" => 10, "from" => "parsecs", "to" => "km"}, request, nil)

      assert {:error, "units couldn't" <> _} =
               Calc.convert("5", "miles", "kg", units: fn _, _ -> {:error, "units couldn't convert that."} end)

      assert {:ok, %{value: "8.04672"}} = Calc.convert("5", "miles", "km", units: fn "5 mile", "km" -> {:ok, "8.04672"} end)
      assert {:error, "Whittle can't convert" <> _} = Calc.convert("5", "miles", "celsius")
    end
  end

  test "it's a part of Whittle that only looks, so needs no model to run" do
    assert Capabilities.module("calc") == Calc
    assert Capabilities.looks?(%{"own" => "calc", "name" => "calculate"})
    assert Capabilities.wrong(%{"own" => "calc", "name" => "calculate"}) == nil
    assert Capabilities.wrong(%{"own" => "calc", "name" => "define"}) =~ "doesn't do"
    assert Capabilities.settled?(%{"kind" => "cli", "commands" => [%{"own" => "calc", "name" => "calculate"}]})
  end

  test "an answer that needs a sum isn't put together until the calculator has worked it out" do
    Whittle.TestEnv.home("calc compose", models: ["maths"])
    assert Whittle.Asks.sum?("how long will my battery last at 10% an hour")
    refute Whittle.Asks.sum?("would 9am in Lima be too early, and will my battery last an hour")
    refute Whittle.Asks.sum?("what time is it in tokyo")

    request = "how long will my battery last at 10% an hour"
    battery = %{model: "mac", request: "how much battery is left", text: "Battery: 82%", verified: true, kind: :specialist}
    sum = %{model: "maths", request: "82 / 10", text: "82 / 10 = 8.2", verified: true, kind: :specialist}
    assert Whittle.Orchestrator.compose(request, [battery]) == nil
    assert Whittle.Orchestrator.compose(request, [battery, sum]) =~ "8.2"
  end

  describe "on this Mac" do
    @describetag :macos

    test "bc works it out exactly" do
      for {typed, said} <- [
            {"84.50*1.15/3", "84.50 * 1.15 / 3 = 32.39 (rounded from 32.39166666666666666666)"},
            {"0.1+0.2", "0.1 + 0.2 = 0.3"},
            {"2^200", "2^200 = 1606938044258990275541962092341162602522202993782792835301376"},
            {"15% of 80", "0.15 * 80 = 12"},
            {"80 + 15%", "80 * 1.15 = 92"},
            {"-2^2", "-2^2 = -4"},
            {"1/3", "1 / 3 = 0.3333333333 (rounded from 0.33333333333333333333)"},
            {"log(1000)", "log(1000) = 3"},
            {"2^-1", "2^-1 = 0.5"}
          ] do
        assert {:ok, r} = Calc.evaluate(typed)
        assert {typed, Calc.said(r)} == {typed, said}
      end
    end

    test "says what bc couldn't do" do
      assert {:error, "That divides by zero."} = Calc.evaluate("1/0")
      assert {:error, "That takes the root of a negative number."} = Calc.evaluate("sqrt(-1)")
    end

    test "the biggest it takes is worked out in time" do
      assert {:ok, %{exact: exact}} = Calc.evaluate("2^10000")
      assert String.length(exact) == 3011
      assert {:ok, _} = Calc.evaluate("exp(9999)")
    end

    test "units converts, and bc does temperatures" do
      assert {:ok, r} = Calc.convert("5", "miles", "km")
      assert Calc.said(r) == "5 miles = 8.04672 km"
      assert {:ok, r} = Calc.convert("-5", "miles", "km")
      assert r.value == "-8.04672"
      assert {:ok, %{value: "0"}} = Calc.convert("0", "kg", "lb")
      assert {:ok, %{value: "62.137119"}} = Calc.convert("100", "km/h", "mph")
      assert {:ok, %{value: "0.00001"}} = Calc.convert("1", "pascal", "bar")
      assert {:ok, r} = Calc.convert("98.6", "fahrenheit", "celsius")
      assert Calc.said(r) == "98.6 °F = 37 °C, worked out as (98.6 - 32) * 5 / 9"
      assert {:ok, %{value: "-40"}} = Calc.convert("-40", "c", "f")
      assert {:ok, %{value: "-17.78"}} = Calc.convert("0", "f", "c")
      assert {:ok, %{value: "273.15"}} = Calc.convert("0", "c", "k")
    end

    test "every unit Whittle names is one units knows" do
      names = for {_, {_, name}} <- Calc.units(), is_binary(name), uniq: true, do: name
      for name <- names, do: assert(match?({:ok, "1"}, Calc.units_run("1 #{name}", name)), name)
    end

    test "the maths model answers, checked, with the sum it worked out" do
      Whittle.TestEnv.home("calc", models: ["maths"])

      for {request, said} <- [
            {"what's 17*23", "17 * 23 = 391"},
            {"15% of 80", "0.15 * 80 = 12"},
            {"convert 5 miles to km", "5 miles = 8.04672 km"},
            {"how much is $84 / 3", "84 / 3 = 28.00"}
          ] do
        assert {:ok, plan} = Kit.plan(request, model: "maths", pick: fn _, _ -> "none" end)
        assert {request, {:ok, said}} == {request, Kit.go(plan)}
      end

      # A wordy one is the tiny model's to read, and what it read is checked: it can't bring a number of its own.
      wordy = "split a 84.50 bill between 3 people with 15% tip"
      read = fn _, ^wordy -> {:ok, %{"sum" => "(84.50 + 15%) / 3"}} end
      assert {:ok, plan} = Kit.plan(wordy, model: "maths", pick: fn _, _ -> "none" end, read: read)
      assert Kit.go(plan) == {:ok, "84.50 * 1.15 / 3 = 32.39 (rounded from 32.39166666666666666666)"}

      made_up = fn _, _ -> {:ok, %{"sum" => "84.50 * 1.15 / 3"}} end
      assert {:error, _} = Kit.plan(wordy, model: "maths", pick: fn _, _ -> "none" end, read: made_up)
    end
  end
end
