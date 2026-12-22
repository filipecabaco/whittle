defmodule Whittle.OwnTest do
  use ExUnit.Case, async: true
  alias Whittle.Own

  test "stopping the large model is Whittle's own, and only named, never run" do
    for said <- ["stop the big model", "please stop the large model", "Unload big models now!", "can you kill my large model?"] do
      assert Own.asked(said) =~ "`whittle stop`", said
    end
  end

  test "it doesn't restart the Mac, typos and all" do
    for said <- ["restart the computeer", "reboot my mac", "please restart the laptop"] do
      assert Own.asked(said) =~ "Apple menu", said
    end
  end

  test "anything more, or anything else, is decided as usual" do
    for said <- [
          "stop the big model from swearing",
          "how do I stop the big model",
          "don't stop the large model",
          "stop the model",
          "stop the big container",
          "restart the redis container",
          "restart the compiler",
          "why did my computer restart",
          "restart",
          ""
        ] do
      assert Own.asked(said) == nil, said
    end
  end
end
