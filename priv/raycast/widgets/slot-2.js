const { createElement: h } = require("react");
const { Card } = require("../card.js");

exports.default = () => h(Card, { slot: 2 });
