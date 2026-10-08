;;; gsh-integration-tests.el --- Live gsh tests -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'gleam-shell)

(defun gsh-test-wait (predicate &optional seconds)
  "Wait up to SECONDS for PREDICATE to return non-nil."
  (let ((deadline (+ (float-time) (or seconds 30))))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.05)
      (when-let* ((process (get-buffer-process (current-buffer)))
                  ((not (process-live-p process)))
                  ((not (funcall predicate))))
        (ert-fail (format "Process exited; shell buffer:\n%s"
                          (buffer-string)))))
    (unless (funcall predicate)
      (ert-fail (format "Timed out; shell buffer:\n%s" (buffer-string))))))

(ert-deftest gsh-test-live-session ()
  (skip-unless (getenv "GSH_TEST_PROJECT"))
  (let* ((root (gsh--project-root (getenv "GSH_TEST_PROJECT")))
         (buffer (with-temp-buffer
                   (setq default-directory root)
                   (insert "7 * 9")
                   (gsh-send-region (point-min) (point-max))
                   (gsh--shell-buffer root nil))))
    (unwind-protect
        (with-current-buffer buffer
          (gsh-test-wait (lambda ()
                           (and gsh--ready
                                (string-match-p "63 : Int" (buffer-string))))
                         120)
          (should (member "gleam/list" gsh--native-candidates))
          (gsh--submit "import gleam/list")
          (gsh-test-wait (lambda () gsh--ready))
          (should (member "list.map" gsh--native-candidates))
          (gsh--submit "let answer = 40 + 2")
          (gsh-test-wait (lambda () gsh--ready))
          (should (member "answer" gsh--native-candidates))
          (insert "answ")
          (let ((gsh-completion-backends '(gsh)))
            (call-interactively #'completion-at-point))
          (should (equal (buffer-substring-no-properties
                          (gsh--input-start) (point-max)) "answer"))
          (delete-region (gsh--input-start) (point-max))
          (gsh--submit "answer")
          (gsh-test-wait (lambda () gsh--ready))
          (should (string-match-p "42 : Int" (buffer-string)))
          (gsh--submit "{\n  let value = answer\n  value + 1\n}")
          (gsh-test-wait (lambda () gsh--ready))
          (should (string-match-p "43 : Int" (buffer-string)))
          ;; A compile reload must keep the line transport usable.
          (gsh--submit ":cc")
          (gsh-test-wait (lambda () gsh--ready))
          (gsh--submit "answer + 2")
          (gsh-test-wait (lambda () gsh--ready))
          (should (string-match-p "44 : Int" (buffer-string)))
          (call-interactively #'gsh-restart)
          (gsh-test-wait (lambda () gsh--ready))
          (should-not (member "answer" gsh--native-candidates))
          (gsh--submit "{\n")
          (gsh-test-wait (lambda () gsh--ready))
          (should (string-match-p "\\.\\.\\.> " (buffer-string)))
          (call-interactively #'gsh-abort-input)
          (gsh-test-wait (lambda () gsh--ready))
          (gsh--submit "6 * 7")
          (gsh-test-wait (lambda () gsh--ready))
          (gsh--submit ":q")
          (gsh-test-wait
           (lambda () (not (comint-check-proc (current-buffer))))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (when-let* ((process (get-buffer-process buffer)))
            (set-process-query-on-exit-flag process nil)
            (set-process-sentinel process #'ignore)
            (delete-process process)))
        (kill-buffer buffer)))))

(define-derived-mode gsh-test-gleam-mode prog-mode "Gleam test"
  "Minimal Gleam mode for a clean Eglot integration session.")

(ert-deftest gsh-test-live-eglot ()
  (skip-unless (getenv "GSH_TEST_PROJECT"))
  (require 'gleam-shell-eglot)
  (let* ((root (gsh--project-root (getenv "GSH_TEST_PROJECT")))
         (source (generate-new-buffer " *gsh-source-test*"))
         (project-find-functions
          (list (lambda (_directory) (cons 'transient root))))
         (eglot-sync-connect 30)
         server)
    (unwind-protect
        (progn
          (with-current-buffer source
            (setq default-directory root
                  buffer-file-name
                  (expand-file-name "src/gsh_integration.gleam" root))
            (insert "import gleam/list\npub fn main() { Nil }\n")
            (gsh-test-gleam-mode)
            (eglot '(gsh-test-gleam-mode) (project-current)
                   'eglot-lsp-server '("gleam" "lsp") '("gleam"))
            (setq server (eglot-current-server))
            (should server))
          (with-temp-buffer
            (gsh-mode)
            (setq default-directory root
                  gsh-eglot-source-buffer source)
            (let ((process (make-pipe-process :name "gsh-lsp-test"
                                             :buffer (current-buffer)
                                             :noquery t)))
              (unwind-protect
                  (progn
                    (set-marker (process-mark process) (point))
                    (insert "list.ma")
                    (let ((capf (gsh-eglot-completion-at-point)))
                      (should (member "list.map" (nth 2 capf))))
                    (erase-buffer)
                    (set-marker (process-mark process) (point))
                    (insert "import gleam/str")
                    (let ((capf (gsh-eglot-completion-at-point)))
                      (should (member "gleam/string" (nth 2 capf)))))
                (gsh-eglot-cleanup)
                (delete-process process)))))
      (when server (eglot-shutdown server))
      (when (buffer-live-p source)
        (with-current-buffer source (set-buffer-modified-p nil))
        (kill-buffer source)))))

(provide 'gsh-integration-tests)
;;; gsh-integration-tests.el ends here
