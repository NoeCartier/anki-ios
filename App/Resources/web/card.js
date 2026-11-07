// License: GNU AGPL, version 3 or later.
// Bridges card pages to the native reviewer via window.webkit.messageHandlers.anki.
(function () {
  function post(msg) {
    try { window.webkit.messageHandlers.anki.postMessage(msg); } catch (e) {}
  }
  // Called from the type-answer <input> (see CardHTML.insertTypeAnswerInput).
  window._typeAnsPress = function (event) {
    if (event.key === "Enter") {
      post({ type: "typeans", value: event.target.value });
      post({ type: "typeansSubmit" });
      event.preventDefault();
    }
  };
  document.addEventListener("input", function (e) {
    if (e.target && e.target.id === "typeans") {
      post({ type: "typeans", value: e.target.value });
    }
  });
  // Tapping the card (outside links/inputs/media) reveals the answer.
  document.addEventListener("click", function (e) {
    if (e.target.closest("a, input, textarea, select, button, video, audio, details, summary, [onclick]")) {
      return;
    }
    post({ type: "tap" });
  });
  document.addEventListener("DOMContentLoaded", function () {
    var input = document.getElementById("typeans");
    if (input && input.tagName === "INPUT") { input.focus(); }
    // Scroll to the answer separator, as desktop does.
    var answer = document.getElementById("answer");
    if (answer) { answer.scrollIntoView({ block: "start" }); }
  });
})();
