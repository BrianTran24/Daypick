// TMS browser helpers. The page works without them; the server checks every rule again.
(function () {
  "use strict";

  // Placeholders are {name} with ASCII word characters, as in the Go code.
  var PLACEHOLDER = /\{(\w+)\}/g;

  function placeholders(text) {
    var seen = {}, out = [], m;
    PLACEHOLDER.lastIndex = 0;
    while ((m = PLACEHOLDER.exec(text)) !== null) {
      if (!seen[m[1]]) { seen[m[1]] = true; out.push(m[1]); }
    }
    return out.sort();
  }

  // Characters a reader sees: code points, without placeholders.
  function length(text) {
    return Array.from(text.replace(PLACEHOLDER, "")).length;
  }

  function lines(text) {
    return text.split("\n").length;
  }

  function intAttr(el, name) {
    var v = el.getAttribute(name);
    return v === null || v === "" ? null : parseInt(v, 10);
  }

  function check(area, showProblems) {
    var text = area.value.replace(/\r\n?/g, "\n");
    var min = intAttr(area, "data-min"), max = intAttr(area, "data-max"), maxLines = intAttr(area, "data-lines");
    var pattern = area.getAttribute("data-pattern") || "";
    var want = (area.getAttribute("data-placeholders") || "").split(",").filter(Boolean).sort();
    var problems = [];
    var n = length(text);

    if (text.trim() === "") {
      problems.push("Bản dịch đang trống.");
    } else {
      var got = placeholders(text);
      var missing = want.filter(function (p) { return got.indexOf(p) < 0; });
      var extra = got.filter(function (p) { return want.indexOf(p) < 0; });
      if (missing.length) problems.push("Thiếu biến: " + missing.map(function (p) { return "{" + p + "}"; }).join(", ") + ".");
      if (extra.length) problems.push("Biến không có trong bản gốc: " + extra.map(function (p) { return "{" + p + "}"; }).join(", ") + ".");
      if (min !== null && n < min) problems.push("Cần tối thiểu " + min + " ký tự, hiện có " + n + ".");
      if (max !== null && n > max) problems.push("Tối đa " + max + " ký tự, hiện có " + n + ".");
      if (maxLines !== null && lines(text) > maxLines) problems.push("Tối đa " + maxLines + " dòng, hiện có " + lines(text) + ".");
      if (pattern) {
        try {
          if (!new RegExp("^(?:" + pattern + ")$", "u").test(text)) problems.push("Không khớp mẫu " + pattern + ".");
        } catch (e) { /* the server checks patterns the browser cannot read */ }
      }
    }

    var form = area.form;
    var counter = form && form.querySelector("[data-counter]");
    if (counter) {
      var label = n + " ký tự";
      if (max !== null) label = n + " / " + max + " ký tự";
      if (min !== null && max === null) label += " (tối thiểu " + min + ")";
      if (maxLines !== null) label += " · " + lines(text) + " / " + maxLines + " dòng";
      counter.textContent = label;
      var tooLong = (max !== null && n > max) || (min !== null && n < min) || (maxLines !== null && lines(text) > maxLines);
      counter.classList.toggle("over", tooLong);
      counter.classList.toggle("good", !tooLong && (min !== null || max !== null));
    }
    var list = form && form.querySelector("[data-problems]");
    if (list && !area.readOnly && showProblems) {
      list.textContent = "";
      problems.forEach(function (p) {
        var li = document.createElement("li");
        li.textContent = p;
        list.appendChild(li);
      });
    }
    area.classList.toggle("invalid", problems.length > 0 && !area.readOnly);
  }

  document.addEventListener("DOMContentLoaded", function () {
    document.querySelectorAll("textarea[data-check]").forEach(function (area) {
      // Keep the server's messages on load; replace them once the text is edited.
      var fromServer = !!(area.form && area.form.querySelector("[data-problems] li"));
      area.addEventListener("input", function () { check(area, true); });
      check(area, !fromServer);
      // Ctrl/Cmd+Enter saves
      area.addEventListener("keydown", function (e) {
        if (e.key === "Enter" && (e.ctrlKey || e.metaKey) && area.form) {
          e.preventDefault();
          var btn = area.form.querySelector("button[name=go][value=stay]");
          if (btn) btn.click();
        }
      });
    });

    document.querySelectorAll("select[data-autosubmit]").forEach(function (sel) {
      sel.addEventListener("change", function () { if (sel.form) sel.form.submit(); });
    });

    document.querySelectorAll("select[data-navigate]").forEach(function (sel) {
      sel.addEventListener("change", function () {
        window.location.href = sel.getAttribute("data-navigate") + encodeURIComponent(sel.value);
      });
    });

    document.querySelectorAll("form[data-confirm]").forEach(function (form) {
      form.addEventListener("submit", function (e) {
        if (!window.confirm(form.getAttribute("data-confirm"))) e.preventDefault();
      });
    });

    // Rejecting needs a note.
    document.querySelectorAll("form.review").forEach(function (form) {
      form.addEventListener("submit", function (e) {
        var btn = e.submitter;
        var note = form.querySelector("input[name=note]");
        if (btn && btn.value === "reject" && note && note.value.trim() === "") {
          e.preventDefault();
          note.focus();
          note.placeholder = "Hãy ghi lý do trả lại";
        }
      });
    });
  });
})();
