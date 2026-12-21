module.exports = {
  multipass: true,
  floatPrecision: 3,
  plugins: [
    { name: "preset-default", params: { overrides: { removeViewBox: false, convertColors: false, removeUnknownsAndDefaults: false } } },
  ],
};
