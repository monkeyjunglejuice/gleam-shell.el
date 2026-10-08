;;; gleam-shell.el --- A Comint frontend for gsh -*- lexical-binding: t; -*-

;; Copyright (C) 2026
;; SPDX-License-Identifier: GPL-3.0-or-later
;; Version: 0.1.0
;; Package-Requires: ((emacs "31.1"))
;; Keywords: languages, processes
;; URL: https://github.com/v4rm4n/gsh

;;; Commentary:
;; Run `gsh-run' in a Gleam project with gsh as a development dependency.
;; Use `gsh-send-region' from source buffers. Completion backends are selected
;; with `gsh-completion-backends'. The bundled Erlang adapter provides line
;; input without replacing gsh's evaluator or command handling.

;;; Code:

(require 'ansi-color)
(require 'cl-lib)
(require 'comint)
(require 'subr-x)
(require 'gleam-shell-gsh)

(defgroup gsh nil
  "Interactive Gleam shells."
  :group 'languages
  :prefix "gsh-")

(defcustom gsh-gleam-program "gleam"
  "Gleam executable used to build the project before starting gsh."
  :type 'string)

(defcustom gsh-erlang-program "erl"
  "Erlang executable used to run gsh."
  :type 'string)

(defcustom gsh-arguments nil
  "Arguments passed to gsh, such as background application modules."
  :type '(repeat string))

(defcustom gsh-completion-backends '(gsh eglot)
  "Completion backends, in priority order.
Select (gsh), (eglot), or (gsh eglot). Eglot uses an existing server
and source buffer selected with `gsh-eglot-set-source-buffer'."
  :type '(set (const :tag "Running gsh" gsh)
              (const :tag "Project Eglot" eglot)))

(defconst gsh--package-directory
  (file-name-directory (or load-file-name buffer-file-name))
  "Directory containing the package and its Erlang adapter.")

(defvar-local gsh--root nil "Root of this shell's Gleam project.")
(defvar-local gsh--ready nil "Non-nil when gsh is waiting for input.")
(defvar-local gsh--starting nil "Non-nil while the project is building.")
(defvar-local gsh--fragment "" "Incomplete transport or escape sequence.")
(defvar-local gsh--queued-input nil "Source input waiting for startup.")

(declare-function gsh-eglot-cleanup "gleam-shell-eglot")
(declare-function gsh-eglot-completion-at-point "gleam-shell-eglot")
(defvar gsh-eglot-source-buffer)
(autoload 'gsh-eglot-set-source-buffer "gleam-shell-eglot" nil t)

(defun gsh--project-root (&optional directory)
  "Find the Gleam project containing DIRECTORY or `default-directory'."
  (let ((directory (or directory default-directory)))
    (when (file-remote-p directory)
      (user-error "gsh requires a local Gleam project"))
    (or (when-let* ((root (locate-dominating-file directory "gleam.toml")))
          (file-name-as-directory (file-truename root)))
        (user-error "No gleam.toml above %s" directory))))

(defun gsh--input-start ()
  "Return the start of live input, or nil without a running process."
  (when-let* ((process (get-buffer-process (current-buffer)))
              ((process-live-p process)))
    (marker-position (process-mark process))))

(defun gsh--completion-bounds ()
  "Return qualified token bounds within live input at point."
  (when-let* ((start (gsh--input-start))
              ((>= (point) start)))
    (save-excursion
      (skip-chars-backward "[:alnum:]_./:" start)
      (let ((begin (point)))
        (skip-chars-forward "[:alnum:]_./:")
        (cons begin (point))))))

(defun gsh-completion-at-point ()
  "Combine the selected completion backends for live shell input."
  (when (and gsh--ready (gsh--completion-bounds))
    (let ((results
           (delq nil
                 (mapcar
                  (lambda (backend)
                    (condition-case err
                        (pcase backend
                          ('gsh (gsh-gsh-completion-at-point))
                          ('eglot
                           (require 'gleam-shell-eglot)
                           (gsh-eglot-completion-at-point)))
                      (error
                       (message "gsh %s completion: %s" backend
                                (error-message-string err))
                       nil)))
                  gsh-completion-backends))))
      (when results
        (let* ((begin (caar results))
               (end (cadar results))
               (origins (make-hash-table :test #'equal))
               (candidates
                (delete-dups
                 (mapcan
                  (lambda (result)
                    (when (and (= begin (nth 0 result))
                               (= end (nth 1 result)))
                      (let ((items (all-completions "" (nth 2 result)))
                            (annotation
                             (plist-get (nthcdr 3 result)
                                        :annotation-function)))
                        (when annotation
                          (mapc (lambda (item)
                                  (puthash item annotation origins))
                                items))
                        items)))
                  results))))
          (list begin end candidates
                :annotation-function
                (lambda (candidate)
                  (when-let* ((annotate (gethash candidate origins)))
                    (funcall annotate candidate)))
                :exclusive 'no))))))

(defun gsh--record (record)
  "Consume an adapter RECORD."
  (cond
   ((string-prefix-p "GSH\t" record)
    (setq gsh--native-candidates
          (mapcar (lambda (item)
                    (decode-coding-string (base64-decode-string item) 'utf-8))
                  (split-string (substring record 4) "\t" t))
          gsh--ready t
          gsh--starting nil)
    (when gsh--queued-input
      (run-at-time 0 nil #'gsh--send-queued (current-buffer))))
   ((equal record "GSH-CLEAR") (comint-clear-buffer))))

(defun gsh--filter-output (text)
  "Remove adapter records and terminal controls from process TEXT.
Keep partial records and escape sequences across process chunks."
  (let* ((text (concat gsh--fragment text))
         (length (length text))
         (position 0)
         pieces)
    (setq gsh--fragment "")
    (while (< position length)
      (let ((control (string-match "[\e\036]" text position)))
        (if (not control)
            (progn (push (substring text position) pieces)
                   (setq position length))
          (push (substring text position control) pieces)
          (if (= (aref text control) 30)
              (if-let* ((end (string-match "\n" text control)))
                  (progn
                    (gsh--record (substring text (1+ control) end))
                    (setq position (1+ end)))
                (setq gsh--fragment (substring text control)
                      position length))
            (cond
             ((and (string-match "\e\\[[0-?]*[ -/]*[@-~]" text control)
                   (= (match-beginning 0) control))
              (let ((end (match-end 0)))
                (when (= (aref text (1- end)) ?m)
                  (push (substring text control end) pieces))
                (setq position end)))
             ((string-match-p "\\`\e\\[[0-?]*[ -/]*\\'"
                              (substring text control))
              (setq gsh--fragment (substring text control)
                    position length))
             ((= (1+ control) length)
              (setq gsh--fragment "\e" position length))
             (t (setq position (+ control 2))))))))
    (ansi-color-apply
     (replace-regexp-in-string "\r" "" (apply #'concat (nreverse pieces))))))

(defun gsh--input-sender (process input)
  "Send INPUT to PROCESS as one UTF-8, base64-framed command."
  (unless gsh--ready (user-error "gsh is not waiting for input"))
  (setq gsh--ready nil)
  (process-send-string
   process
   (concat "\037"
           (base64-encode-string (encode-coding-string input 'utf-8) t)
           "\n")))

(defun gsh-send-input ()
  "Submit the current input to gsh."
  (interactive)
  (unless gsh--ready (user-error "gsh is not waiting for input"))
  (comint-send-input))

(defun gsh-abort-input ()
  "Discard pending input and cancel a gsh continuation prompt."
  (interactive)
  (unless gsh--ready (user-error "gsh is not waiting for input"))
  (delete-region (gsh--input-start) (point-max))
  (gsh--input-sender (get-buffer-process (current-buffer)) "\030"))

(defun gsh--erlang-string (string)
  "Quote STRING as an Erlang string literal."
  (concat "\"" (replace-regexp-in-string
                "[\\\\\"]" (lambda (match) (concat "\\" match))
                string t t) "\""))

(defun gsh--runtime-sentinel (process event)
  "Record termination of PROCESS with EVENT and release its context."
  (when (memq (process-status process) '(exit signal))
    (when-let* ((buffer (process-buffer process))
                ((buffer-live-p buffer)))
      (with-current-buffer buffer
        (setq gsh--ready nil gsh--queued-input nil
              gsh--native-candidates nil)
        (when (fboundp 'gsh-eglot-cleanup) (gsh-eglot-cleanup))
        (let ((inhibit-read-only t))
          (save-excursion
            (goto-char (point-max))
            (insert (format "\nProcess gsh %s" event))))))))

(defun gsh--start-runtime ()
  "Start the Erlang adapter in the current shell buffer."
  (let* ((adapter (expand-file-name "gsh-emacs.erl" gsh--package-directory))
         (expression
          (format
           (concat "{ok,gsh_emacs,B}=compile:file(%s,[binary,report_errors]),"
                   "{module,gsh_emacs}=code:load_binary(gsh_emacs,%s,B),"
                   "gsh_emacs:main().")
           (gsh--erlang-string adapter) (gsh--erlang-string adapter))))
    (let ((process-connection-type nil))
      (apply #'make-comint-in-buffer
             "gsh" (current-buffer) gsh-erlang-program nil
             (append (list "-noshell" "-eval" expression "-extra")
                     gsh-arguments)))
    (let ((process (get-buffer-process (current-buffer))))
      (set-process-coding-system process 'utf-8-unix 'utf-8-unix)
      (set-process-sentinel process #'gsh--runtime-sentinel)
      (set-process-query-on-exit-flag process t))))

(defun gsh--build-sentinel (process event)
  "Start gsh when build PROCESS finishes; otherwise report EVENT."
  (when (memq (process-status process) '(exit signal))
    (when-let* ((buffer (process-buffer process))
                ((buffer-live-p buffer)))
      (with-current-buffer buffer
        (setq gsh--starting nil)
        (if (and (eq (process-status process) 'exit)
                 (zerop (process-exit-status process)))
            (condition-case err
                (gsh--start-runtime)
              (error
               (setq gsh--queued-input nil)
               (goto-char (point-max))
               (insert (format "\ngsh: %s\n" (error-message-string err)))))
          (setq gsh--queued-input nil)
          (goto-char (point-max))
          (insert (format "\nGleam build %s" event)))))))

(defun gsh--start ()
  "Build and launch gsh in the current shell buffer."
  (dolist (program (list gsh-gleam-program gsh-erlang-program))
    (unless (executable-find program)
      (user-error "Executable not found: %s" program)))
  (setq gsh--ready nil gsh--starting t gsh--fragment ""
        gsh--native-candidates nil)
  (let ((process
         (make-process :name "gsh-build" :buffer (current-buffer)
                       :command (list gsh-gleam-program "build"
                                      "--target" "erlang")
                       :connection-type 'pipe :coding 'utf-8-unix
                       :filter #'comint-output-filter
                       :sentinel #'gsh--build-sentinel)))
    (set-marker (process-mark process) (point-max))))

(defun gsh--shell-buffer (root source)
  "Return the shell for ROOT, starting it if needed, with SOURCE context."
  (let* ((name (format "*gsh:%s:%s*"
                       (file-name-nondirectory (directory-file-name root))
                       (substring (secure-hash 'sha1 root) 0 6)))
         (buffer (get-buffer-create name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'gsh-mode) (gsh-mode))
      (setq default-directory root gsh--root root)
      (when (and (buffer-live-p source)
                 (with-current-buffer source
                   (and buffer-file-name
                        (string-suffix-p ".gleam" buffer-file-name)
                        (when-let* ((source-root
                                     (locate-dominating-file
                                      default-directory "gleam.toml")))
                          (equal root (file-name-as-directory
                                       (file-truename source-root)))))))
        (unless (eq (and (local-variable-p 'gsh-eglot-source-buffer)
                         gsh-eglot-source-buffer) source)
          (when (fboundp 'gsh-eglot-cleanup) (gsh-eglot-cleanup))
          (setq-local gsh-eglot-source-buffer source)))
      (unless (comint-check-proc buffer) (gsh--start)))
    buffer))

;;;###autoload
(defun gsh-run (&optional directory)
  "Open the project's gsh session.
With a prefix argument, ask for DIRECTORY containing gleam.toml."
  (interactive (list (when current-prefix-arg
                       (read-directory-name "Gleam project: "))))
  (pop-to-buffer (gsh--shell-buffer (gsh--project-root directory)
                                  (current-buffer))))

(defun gsh-restart ()
  "Stop and rebuild the current gsh session."
  (interactive)
  (unless (derived-mode-p 'gsh-mode) (user-error "Not a gsh buffer"))
  (when-let* ((process (get-buffer-process (current-buffer))))
    (set-process-sentinel process #'ignore)
    (delete-process process))
  (when (fboundp 'gsh-eglot-cleanup) (gsh-eglot-cleanup))
  (setq gsh--queued-input nil)
  (goto-char (point-max))
  (insert "\nRestarting gsh\n")
  (gsh--start))

(defun gsh--submit (input)
  "Insert INPUT at the prompt and submit it."
  (unless (string-empty-p
           (buffer-substring-no-properties (gsh--input-start) (point-max)))
    (user-error "The gsh buffer already has pending input"))
  (goto-char (point-max))
  (insert input)
  (gsh-send-input))

(defun gsh--send-queued (buffer)
  "Send startup input once BUFFER has a prompt."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and gsh--ready gsh--queued-input)
        (let ((input gsh--queued-input))
          (setq gsh--queued-input nil)
          (condition-case err (gsh--submit input)
            (user-error (message "%s" (error-message-string err)))))))))

;;;###autoload
(defun gsh-send-region (begin end)
  "Send the region from BEGIN to END to the project's gsh session."
  (interactive "r")
  (let* ((input (buffer-substring-no-properties begin end))
         (buffer (gsh--shell-buffer (gsh--project-root) (current-buffer))))
    (with-current-buffer buffer
      (cond
       (gsh--ready (gsh--submit input))
       (gsh--starting
        (when gsh--queued-input (user-error "Source input already queued"))
        (setq gsh--queued-input input))
       (t (user-error "gsh is busy"))))
    (display-buffer buffer)))

(defvar gsh-mode-syntax-table
  (let ((table (make-syntax-table)))
    (modify-syntax-entry ?_ "w" table)
    (modify-syntax-entry ?/ ". 12" table)
    (modify-syntax-entry ?\n ">" table)
    table)
  "Syntax table for Gleam shell input.")

(defvar gsh-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map comint-mode-map)
    (define-key map (kbd "RET") #'gsh-send-input)
    (define-key map (kbd "TAB") #'completion-at-point)
    (define-key map (kbd "C-j") #'newline)
    (define-key map (kbd "C-c C-k") #'gsh-abort-input)
    (define-key map (kbd "C-c C-z") #'gsh-restart)
    map)
  "Keymap for `gsh-mode'.")

;;;###autoload
(define-derived-mode gsh-mode comint-mode "Gleam Shell"
  "Major mode for a gsh session.
\\<gsh-mode-map>\\[gsh-send-input] submits input; \\[newline]
inserts a newline. History and process controls use Comint bindings."
  :syntax-table gsh-mode-syntax-table
  (setq-local comint-prompt-regexp
              "^\\(?:gsh([0-9]+)\\|pry(.*)\\|\\.\\.\\.\\)> ")
  (setq-local comint-use-prompt-regexp t)
  (setq-local comint-prompt-read-only t)
  (setq-local comint-input-sender #'gsh--input-sender)
  (setq-local comint-process-echoes nil)
  (setq-local completion-at-point-functions '(gsh-completion-at-point))
  (setq-local font-lock-defaults
              `(((,(regexp-opt '("as" "assert" "case" "const" "fn"
                                  "if" "import" "let" "opaque" "panic"
                                  "pub" "todo" "type" "use") 'symbols)
                  . font-lock-keyword-face))))
  (add-hook 'comint-preoutput-filter-functions #'gsh--filter-output nil t)
  (add-hook 'kill-buffer-hook
            (lambda ()
              (when (fboundp 'gsh-eglot-cleanup) (gsh-eglot-cleanup)))
            nil t))

(provide 'gleam-shell)
;;; gleam-shell.el ends here
