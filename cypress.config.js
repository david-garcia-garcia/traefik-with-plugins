const { defineConfig } = require('cypress')

module.exports = defineConfig({
  e2e: {
    baseUrl: 'http://localhost:8080',
    supportFile: false,
    video: false,
    // Dashboard lists load 10 rows at a time and fetch more only when the end is
    // on screen. Keep the viewport tall so every page loads.
    viewportHeight: 2000,
    screenshotOnRunFailure: true,
    defaultCommandTimeout: 10000,
    requestTimeout: 10000,
    responseTimeout: 10000,
  },
})

