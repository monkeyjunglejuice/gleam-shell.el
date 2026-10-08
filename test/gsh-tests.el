;;; gsh-tests.el --- Shell transport tests -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'gleam-shell)

(defmacro gsh-test-with-process (&rest body)
  "Evaluate BODY in a shell buffer with a live pipe process."
  (declare (indent 0) (debug t))
  `(with-temp-buffer
     (gsh-mode)
     (let ((process (make-pipe-process :name "gsh-test"
                                      :buffer (current-buffer)
                                      :noquery t)))
       (unwind-protect (progn ,@body)
         (delete-process process)))))

(ert-deftest gsh-test-fragmented-output ()
  (with-temp-buffer
    (gsh-mode)
    (let* ((record (concat "\036GSH\t"
                           (base64-encode-string "list.map" t) "\t"
                           (base64-encode-string
                            (encode-coding-string "名前" 'utf-8) t)
                           "\n"))
           (wire (concat "\e[?2004h\e[32mresult\e[0m\r\n"
                         "gsh(2)> " record))
           (output (mapconcat #'gsh--filter-output
                              (mapcar #'char-to-string wire) "")))
      (should (equal (substring-no-properties output) "result\ngsh(2)> "))
      (should (get-text-property 0 'font-lock-face output))
      (should (equal gsh--native-candidates '("list.map" "名前")))
      (should gsh--ready)
      (should (equal gsh--fragment "")))))

(ert-deftest gsh-test-multiple-records ()
  (with-temp-buffer
    (gsh-mode)
    (should (equal (gsh--filter-output
                    "first\036GSH\tbGV0\nsecond\036GSH\tdHlwZQ==\n")
                   "firstsecond"))
    (should (equal gsh--native-candidates '("type")))))

(ert-deftest gsh-test-input-framing ()
  (with-temp-buffer
    (gsh-mode)
    (setq gsh--ready t)
    (let ((input "{\n  let x = \"λ\"\n  x\n}") sent)
      (cl-letf (((symbol-function 'process-send-string)
                 (lambda (_process string) (setq sent string))))
        (gsh--input-sender 'process input))
      (should (= (aref sent 0) 31))
      (should (equal (decode-coding-string
                      (base64-decode-string (substring sent 1 -1)) 'utf-8)
                     input))
      (should-not gsh--ready)
      (should-error (gsh--input-sender 'process input) :type 'user-error))))

(ert-deftest gsh-test-completion-live-bounds ()
  (gsh-test-with-process
    (insert "old output\ngsh(1)> ")
    (set-marker (process-mark process) (point))
    (let ((start (point)))
      (insert "import gleam/li")
      (should (equal (gsh--completion-bounds)
                     (cons (+ start 7) (point))))
      (goto-char 2)
      (should-not (gsh--completion-bounds)))))

(ert-deftest gsh-test-backend-selection-and-merging ()
  (gsh-test-with-process
    (set-marker (process-mark process) (point))
    (insert "list.ma")
    (setq gsh--ready t gsh--native-candidates '("list.map"))
    (let ((gsh-completion-backends '(gsh eglot)))
      (require 'gleam-shell-eglot)
      (cl-letf (((symbol-function 'gsh-eglot-completion-at-point)
                 (lambda ()
                   (list 1 (point-max) '("list.map" "list.map_fold")
                         :annotation-function (lambda (_) " Int")))))
        (let ((capf (gsh-completion-at-point)))
          (should (equal (nth 2 capf) '("list.map" "list.map_fold")))
          (should (equal (funcall (plist-get (nthcdr 3 capf)
                                            :annotation-function)
                                 "list.map") " Int"))))
      (setq gsh-completion-backends '(gsh))
      (should (equal (nth 2 (gsh-completion-at-point)) '("list.map"))))))

(ert-deftest gsh-test-backend-error-falls-back ()
  (gsh-test-with-process
    (set-marker (process-mark process) (point))
    (insert "va")
    (setq gsh--ready t gsh--native-candidates '("value"))
    (let ((gsh-completion-backends '(eglot gsh)))
      (require 'gleam-shell-eglot)
      (cl-letf (((symbol-function 'gsh-eglot-completion-at-point)
                 (lambda () (error "Server disconnected"))))
        (should (equal (nth 2 (gsh-completion-at-point)) '("value")))))))

(ert-deftest gsh-test-prompt-forms ()
  (with-temp-buffer
    (gsh-mode)
    (dolist (prompt '("gsh(12)> " "...> " "pry(name)> "))
      (should (string-match-p comint-prompt-regexp prompt)))))

(ert-deftest gsh-test-project-root ()
  (let ((root (make-temp-file "gsh-project" t)))
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name "gleam.toml" root)
            (insert "name = \"example\"\n"))
          (make-directory (expand-file-name "src/nested" root) t)
          (should (equal (gsh--project-root
                          (expand-file-name "src/nested" root))
                         (file-name-as-directory (file-truename root)))))
      (delete-directory root t))))

(provide 'gsh-tests)
;;; gsh-tests.el ends here
