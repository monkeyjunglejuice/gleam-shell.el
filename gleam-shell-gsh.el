;;; gleam-shell-gsh.el --- Native gsh completion -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Candidates come from the running shell's editor, including live bindings,
;; imported functions, keywords and project modules. No evaluation is needed.

;;; Code:

(declare-function gsh--completion-bounds "gleam-shell")

(defvar-local gsh--native-candidates nil
  "Completion candidates from the current gsh prompt.")

(defun gsh-gsh-completion-at-point ()
  "Return a CAPF using the running gsh session's candidates."
  (when-let* ((bounds (gsh--completion-bounds))
              (candidates gsh--native-candidates))
    (list (car bounds) (cdr bounds) candidates :exclusive 'no)))

(provide 'gleam-shell-gsh)
;;; gleam-shell-gsh.el ends here
