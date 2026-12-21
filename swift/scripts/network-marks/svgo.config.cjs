module.exports = {
  multipass: true,
  plugins: [
    { name: "preset-default", params: { overrides: { removeViewBox: false, inlineStyles: { onlyMatchedOnce: false } } } },
    "convertStyleToAttrs",
    "removeStyleElement",
    "removeScriptElement",
  ],
};
