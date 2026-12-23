;;; init-hermes.el --- Native Hermes chats -*- lexical-binding: t; -*-

(use-package hermes
        :straight (hermes :type git :host github :repo "yurii-tov/emacs-hermes"
                          :files ("lisp/*.el"))
        :commands (hermes-chat hermes-switch-to-chat hermes-chat-resume-session))

;; Opening a chat directly can bypass hermes.el and its session picker.
(autoload 'hermes-sessions--read-resume-choice "hermes-sessions")
(with-eval-after-load 'hermes-chat
        (unless hermes-chat--read-session-choice-function
                (setq hermes-chat--read-session-choice-function
                      #'hermes-sessions--read-resume-choice)))

(defun my/hermes (&optional directory)
       "Start Hermes in DIRECTORY, or switch chats from an existing chat."
       (interactive)
       (if (and (not directory) (derived-mode-p 'hermes-chat-mode))
               (call-interactively #'hermes-switch-to-chat)
               (let* ((dir (or directory (read-directory-name "Hermes directory: " nil nil t)))
                      (default-directory (file-name-as-directory (expand-file-name dir))))
                     (hermes-chat))))

(defun my/hermes-shell-command (args)
       "Read the command from structured tool ARGS or their verbose JSON form."
       (when (stringp args)
             (setq args (condition-case nil (json-parse-string args) (json-error nil))))
       (hermes-transport--non-blank-string (hermes-transport--get args 'command)))

(defun my/hermes-history-tool (original message)
       "Keep only the displayable result when restoring a tool entry."
       (let ((entry (funcall original message)))
            (if (eq (plist-get entry :role) 'tool)
                    (my/hermes-restore-tool entry message)
                    entry)))

(defun my/hermes-restore-tool (entry message)
       (let ((command (my/hermes-shell-command (hermes-transport--get message 'args)))
             (text (plist-get (hermes-transport-history-projection message) :content)))
            (when command (setq entry (plist-put entry :my-command command)))
            (unless (equal text (hermes-transport--get message 'context))
                    (setq entry (plist-put entry :my-result text)))
            entry))

(defun my/hermes-field-text (pair)
       (let ((key (string-remove-prefix ":" (format "%s" (car pair))))
             (text (my/hermes-value-text (cdr pair))))
            (unless (string-empty-p text)
                    (concat (string-replace "_" " " key) ": " text))))

(defun my/hermes-value-text (value)
       "Render structured VALUE as readable lines, leaving literal strings alone."
       (cond
        ((memq value '(nil :null :json-null)) "")
        ((memq value '(:false :json-false)) "false")
        ((eq value t) "true")
        ((stringp value) value)
        ((hermes-transport--object-p value)
         (string-join (delq nil (mapcar #'my/hermes-field-text (map-pairs value))) "\n"))
        ((sequencep value) (mapconcat #'my/hermes-value-text value "\n"))
        (t (format "%s" value))))

(defun my/hermes-decode-result (result)
       (if (and (stringp result) (string-match-p "\\`[[:space:]]*[[{]" result))
               (condition-case nil (json-parse-string result) (json-error result))
               result))

(defun my/hermes-match-text (hit)
       (if-let* ((path (hermes-transport--get hit 'path))
                 (line (hermes-transport--get hit 'line))
                 (text (hermes-transport--get hit 'content)))
                       (format "%s:%s: %s" path line text)
               (my/hermes-value-text hit)))

(defun my/hermes-result-body (data)
       "Return nil for missing output, but keep an explicitly empty string."
       (cl-loop for key in '(output stdout diff matches_text content text matches files)
                for value = (hermes-transport--get data key)
                unless (memq value '(nil :null :json-null))
                return (if (and (eq key 'matches) (or (listp value) (vectorp value)))
                               (mapconcat #'my/hermes-match-text value "\n")
                               (my/hermes-value-text value))))

(defun my/hermes-write-summary (data)
       (let ((bytes (hermes-transport--get data 'bytes_written))
             (path (hermes-transport--get data 'path)))
            (when (numberp bytes)
                  (format "Wrote %s bytes%s" bytes (if path (format " to %s" path) "")))))

(defun my/hermes-diagnostic (key value)
       (cond ((memq value '(nil :null :json-null :false :json-false)) nil)
             ((equal value "") nil)
             ((and (eq key 'lint) (member (hermes-transport--get value 'status)
                                          '("skipped" "ok" "passed"))) nil)
             ((eq key 'error) (concat "Error: " (my/hermes-value-text value)))
             (t (my/hermes-value-text value))))

(defun my/hermes-diagnostics (data)
       (let ((code (hermes-transport--get data 'exit_code)))
            (append (cl-loop for key in '(stderr error warning _warning lint)
                             collect (my/hermes-diagnostic key (hermes-transport--get data key)))
                    (list (unless (member code '(nil 0 "0" :null :json-null))
                                  (format "Exit code: %s" code))
                          (when (eq (hermes-transport--get data 'truncated) t)
                                "[Output truncated]")))))

(defun my/hermes-result-text (result)
       "Unwrap one Hermes envelope, never JSON printed by the command itself."
       (let* ((data (my/hermes-decode-result result))
              (parts (delq nil (cl-list* (my/hermes-result-body data)
                                         (my/hermes-write-summary data)
                                         (my/hermes-diagnostics data))))
              (lines (or parts (list (my/hermes-value-text data))))
              (text (mapconcat (lambda (s) (string-remove-suffix "\n" s))
                               (delete "" lines) "\n")))
             (if (string-empty-p text) "(No output)" text)))

(defun my/hermes-tool-body (content command result)
       "Format details only when the user expands the tool."
       (let ((header (cond (command (concat "$ " (hermes-chat--sanitize-content command)))
                           ((not (equal content (hermes-chat--first-line content))) content)))
             (output (when result (hermes-chat--sanitize-content (my/hermes-result-text result)))))
            (string-join (delq nil (list header output)) "\n")))

(defun my/hermes-tool-details (entry event content)
       (let* ((command (or (plist-get entry :my-command)
                           (my/hermes-shell-command (plist-get event :args))))
              (result (or (hermes-transport--non-blank-string (plist-get event :result-text))
                          (plist-get event :result) (plist-get entry :my-result))))
             (when (equal result "") (setq result nil))
             (when (or command result)
                   (list (hermes-chat--first-line content)
                         (lambda () (my/hermes-tool-body content command result)) nil))))

(defun my/hermes-tool-disclosure (original entry content blocks)
       "Leave specialised cards and interactive prompts to Hermes."
       (let ((event (plist-get (plist-get entry :metadata) :event)))
            (or (and (eq (plist-get entry :role) 'tool) (not blocks)
                     (not (plist-get event :prompt-request-p))
                     (my/hermes-tool-details entry event content))
                (funcall original entry content blocks))))

(defun my/hermes-tool-header-p ()
       (when-let* ((node (hermes-chat--entry-node-at (point))))
               (and (eq (plist-get (ewoc-data node) :role) 'tool)
                    (= (line-beginning-position) (ewoc-location node)))))

(defun my/hermes-tab ()
       "Toggle transcript details or use Hermes completion/navigation."
       (interactive)
       (let* ((transcript (< (point) hermes-chat--input-marker))
              (toggle (and transcript
                           (text-property-any (line-beginning-position) (line-end-position)
                                              'action #'hermes-chat--toggle-entry-button))))
             (cond (toggle (save-excursion (button-activate (button-at toggle))))
                   ((and transcript (my/hermes-tool-header-p))
                    (message "No expandable tool output on this row"))
                   (t (hermes-chat-tab)))))

(with-eval-after-load 'hermes-chat
        (advice-add 'hermes-chat--history-entry :around #'my/hermes-history-tool)
        (advice-add 'hermes-chat--transient-disclosure :around #'my/hermes-tool-disclosure)
        ;; Text buttons bind TAB to forward-button ahead of Evil's maps.
        (define-key hermes-chat-mode-map [remap forward-button] #'my/hermes-tab)
        (define-key hermes-chat-mode-map (kbd "C-c RET") #'hermes-chat-send)
        (define-key hermes-chat-mode-map (kbd "C-<return>") #'hermes-chat-send)
        (with-eval-after-load 'evil
                (evil-define-key '(normal motion insert) hermes-chat-mode-map
                        (kbd "TAB") #'my/hermes-tab
                        (kbd "<tab>") #'my/hermes-tab)
                (evil-define-key 'insert hermes-chat-mode-map
                        (kbd "RET") #'newline
                        (kbd "C-c RET") #'hermes-chat-send
                        (kbd "C-<return>") #'hermes-chat-send)))

;; Hermes 1.0.6 rejects the native client's optional Emacs source tag.
(defun my/hermes-compat-source (args)
       "Omit the Emacs source tag on session creation and resumption."
       (when (and (member (nth 1 args) '("session.create" "session.resume"))
                  (equal (alist-get 'source (nth 2 args)) "emacs"))
             (setf (nth 2 args) (seq-remove (lambda (pair) (eq (car pair) 'source))
                                            (nth 2 args))))
       args)

(with-eval-after-load 'hermes-dashboard-transport
        (advice-add 'hermes-dashboard-transport-request :filter-args
                    #'my/hermes-compat-source))

(defun my/hermes-language ()
       (pcase (and buffer-file-name (file-name-extension buffer-file-name))
              ("rs" "rust") ("el" "elisp") ("py" "python")
              ((or "cpp" "cc" "hpp") "cpp")
              (_ (string-remove-suffix "-ts" (string-remove-suffix "-mode" (symbol-name major-mode))))))

(defun my/hermes-code-block (text)
       (let ((fence "```"))
            (while (string-search fence text) (setq fence (concat fence "`")))
            (format "%s%s\n%s\n%s\n\n" fence (my/hermes-language) text fence)))

(defun my/hermes-source-snippet (beg end)
       "Capture the line range and unsaved source before switching to chat."
       (let* ((first (line-number-at-pos beg t))
              (last (line-number-at-pos (max beg (1- end)) t))
              (text (buffer-substring-no-properties beg end))
              (range (if (= first last) (number-to-string first) (format "%d-%d" first last))))
             (cons range (my/hermes-code-block (string-remove-suffix "\n" text)))))

(defun my/hermes-select-draft ()
       (pcase (hermes-chat--live-buffers)
              ('nil (hermes-chat))
              (`(,chat) (hermes-switch-to-chat chat))
              (_ (call-interactively #'hermes-switch-to-chat)))
       (unless (derived-mode-p 'hermes-chat-mode) (user-error "No Hermes draft")))

(defun my/hermes-draft-separator (draft)
       (cond ((or (string-empty-p draft) (string-suffix-p "\n\n" draft)) "")
             ((string-suffix-p "\n" draft) "\n")
             (t "\n\n")))

(defun my/hermes-append-source (file name snippet)
       "Resolve FILE relative to the destination chat, not the source buffer."
       (widen)
       (goto-char (point-max))
       (insert (my/hermes-draft-separator (hermes-chat-input-string))
               (format "`%s:%s`\n%s" (if file (file-relative-name file default-directory) name)
                       (car snippet) (cdr snippet)))
       (when (bound-and-true-p evil-local-mode) (evil-insert-state)))

(defun my/hermes-context ()
       "Append the selection or current line to a Hermes draft without sending."
       (interactive)
       (when (derived-mode-p 'hermes-chat-mode) (user-error "Run this from the source buffer"))
       (require 'hermes-chat)
       (let ((file buffer-file-name) (name (buffer-name))
             (snippet (if (use-region-p)
                              (my/hermes-source-snippet (region-beginning) (region-end))
                              (my/hermes-source-snippet (line-beginning-position) (line-end-position)))))
            (my/hermes-select-draft)
            (my/hermes-append-source file name snippet)))


(provide 'init-hermes)
