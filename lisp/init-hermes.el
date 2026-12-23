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

(defun my/hermes-parse-args (args)
       (if (stringp args)
           (condition-case nil (json-parse-string args) (json-error nil))
         args))

(defun my/hermes-source (name args)
       "Return the language and complete source of an executable tool."
       (let* ((python (equal name "execute_code"))
              (key (if python 'code 'command))
              (text (hermes-transport--get (my/hermes-parse-args args) key)))
             (when (hermes-transport--non-blank-string text)
                   (cons (if python 'python 'shell) text))))

(defvar my/hermes-history-calls nil
        "Visible calls in the current history render only.")

(defun my/hermes-with-history-calls (original &rest args)
       (let ((my/hermes-history-calls (make-hash-table :test #'equal)))
            (apply original args)))

(defun my/hermes-index-calls (message)
       (let ((calls (hermes-transport--get message 'tool_calls)))
            (when (stringp calls)
                  (setq calls (condition-case nil (json-parse-string calls) (json-error nil))))
            (when (or (listp calls) (vectorp calls))
                  (mapc #'my/hermes-index-call calls))))

(defun my/hermes-index-call (call)
       (when-let* ((id (hermes-transport--non-blank-string (hermes-transport--get call 'id))))
                  (puthash id (or (hermes-transport--get call 'function) call)
                           my/hermes-history-calls)))

(defun my/hermes-history-tool (original message)
       "Associate separately stored arguments with visible results by call ID."
       (let ((entry (funcall original message)))
            (when (and my/hermes-history-calls
                       (equal (hermes-transport--get message 'role) "assistant")
                       (hermes-transport-history-projection message))
                  (my/hermes-index-calls message))
            (if (eq (plist-get entry :role) 'tool)
                (my/hermes-restore-tool entry message)
              entry)))

(defun my/hermes-history-name (message call)
       (let ((label (hermes-transport--get message 'name)))
            (or (unless (equal label "tool") (hermes-transport--non-blank-string label))
                (hermes-transport--non-blank-string (hermes-transport--get message 'tool_name))
                (hermes-transport--non-blank-string (hermes-transport--get call 'name))
                "tool")))

(defun my/hermes-history-header (message name args)
       (let ((detail (or (hermes-transport--non-blank-string (hermes-transport--get message 'context))
                         (hermes-chat--tool-args-detail (list :args args) name))))
            (if detail (format "%s: %s" name (truncate-string-to-width
                                               (hermes-chat--first-line detail) 80 nil nil "…"))
              name)))

(defun my/hermes-restore-tool (entry message)
       (let* ((id (plist-get entry :tool-call-id))
              (call (and id my/hermes-history-calls (gethash id my/hermes-history-calls)))
              (args (or (hermes-transport--get message 'args) (hermes-transport--get call 'arguments)))
              (name (my/hermes-history-name message call))
              (data (my/hermes-parse-args args))
              (text (plist-get (hermes-transport-history-projection message) :content)))
             (when (or call data (hermes-transport--get message 'tool_name))
                   (setf (plist-get entry :content)
                         (hermes-chat--sanitize-content (my/hermes-history-header message name data))))
             (when-let* ((source (my/hermes-source name data)))
                        (setq entry (plist-put entry :my-source source)))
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

(defface my/hermes-terminal-output
         '((t (:inherit (markdown-code-face fixed-pitch default) :extend t)))
         "Plain terminal output, styled like an unlabelled Markdown block.")

(defun my/hermes-terminal-toggle (args)
       "Replace the preview with its short label when expanded."
       (pcase-let* ((`(,entry ,summary ,expanded ,_face ,help) args)
                    (label (and (not (string-empty-p summary))
                                (get-text-property 0 'my/hermes-label summary))))
                   (if label (list entry (if expanded label summary) expanded 'default help) args)))

(defun my/hermes-terminal-summary (command)
       "Skip a simple directory change in the preview only."
       (let* ((text (string-trim (hermes-chat--sanitize-content command)))
              (line (hermes-chat--first-line text))
              (preview line))
             (when (string-match "\\`cd[ \t]+[[:alnum:]_./~+-]+[ \t]*\\(?:;\\|&&\\)[ \t]*\\(.+\\)" line)
                   (setq preview (match-string 1 line)))
             (unless (equal text line) (setq preview (concat preview " …")))
             (concat (propertize "💻 " 'my/hermes-label "💻")
                     (truncate-string-to-width preview 40 nil nil "…"))))

(defvar-local my/hermes-open-outputs nil
              "Terminal entries whose nested output is fully expanded.")

(defun my/hermes-line-count (text)
       (let ((n (+ (cl-count ?\n text) (if (string-suffix-p "\n" text) 0 1))))
            (format "(%d %s)" n (if (= n 1) "line" "lines"))))

(defun my/hermes-source-summary (source)
       (if (eq (car source) 'python)
           (propertize (concat "🐍 Python " (my/hermes-line-count (cdr source)))
                       'my/hermes-label "🐍 Python")
         (my/hermes-terminal-summary (cdr source))))

(defun my/hermes-output-preview (output id)
       "Show only the line count until the nested output is opened."
       (let* ((open (member id my/hermes-open-outputs))
              (label (concat (if open "▾" "▸") " Output " (my/hermes-line-count output))))
             (concat (propertize label 'my/hermes-output-id id)
                     (when open (concat "\n" output)))))

(defun my/hermes-toggle-output (button)
       (let ((id (button-get button 'my/hermes-output-id)))
            (if (member id my/hermes-open-outputs)
                (setq my/hermes-open-outputs (delete id my/hermes-open-outputs))
              (push id my/hermes-open-outputs))
            (hermes-chat--update-entry id #'copy-sequence t)))

(defun my/hermes-reset-output (id)
       (setq my/hermes-open-outputs (delete id my/hermes-open-outputs)))

(defun my/hermes-source-body (source output id)
       (let ((text (hermes-chat--sanitize-content (cdr source))))
            (concat (propertize (if (eq (car source) 'shell) (concat "$ " text) text)
                                'my/hermes-command (car source))
                    (when output (concat "\n\n" (my/hermes-output-preview output id))))))

(defun my/hermes-tool-body (content source result id)
       (let ((output (when result (hermes-chat--sanitize-content (my/hermes-result-text result)))))
            (if source (my/hermes-source-body source output id)
              (if (equal content (hermes-chat--first-line content)) output
                (concat content "\n" output)))))

(defun my/hermes-tool-details (entry event content)
       (let* ((source (or (plist-get entry :my-source)
                          (my/hermes-source (hermes-chat--tool-name event) (plist-get event :args))))
              (result (or (hermes-transport--non-blank-string (plist-get event :result-text))
                          (plist-get event :result) (plist-get entry :my-result))))
             (when (equal result "") (setq result nil))
             (when (or source result)
                   (list (if source (my/hermes-source-summary source) (hermes-chat--first-line content))
                         (lambda () (my/hermes-tool-body content source result (plist-get entry :id))) nil))))

(defun my/hermes-tool-disclosure (original entry content blocks)
       "Leave specialised cards and interactive prompts to Hermes."
       (let ((event (plist-get (plist-get entry :metadata) :event)))
            (or (and (eq (plist-get entry :role) 'tool) (not blocks)
                     (not (plist-get event :prompt-request-p))
                     (my/hermes-tool-details entry event content))
                (funcall original entry content blocks))))

(defun my/hermes-style-output (beg end)
       "Indent visually, leaving copied output unchanged."
       (add-text-properties beg end '(face default line-prefix "      " wrap-prefix "      "))
       (if (get-text-property beg 'my/hermes-command)
           (my/hermes-style-terminal beg end)
         (my/hermes-style-locations beg end)))

(defun my/hermes-style-terminal (beg end)
       (let ((stop (next-single-property-change beg 'my/hermes-command nil end)))
            (put-text-property beg stop 'face
                               (if (eq (get-text-property beg 'my/hermes-command) 'python)
                                   'my/hermes-terminal-output 'font-lock-string-face))
            (when (< (+ stop 2) end)
                  (my/hermes-style-preview (+ stop 2) end))))

(defun my/hermes-style-preview (beg end)
       (let ((stop (next-single-property-change beg 'my/hermes-output-id nil end)))
            (when (get-text-property beg 'my/hermes-output-id)
                  (make-text-button beg stop 'action #'my/hermes-toggle-output
                                    'face 'link 'follow-link t 'mouse-face 'highlight)
                  (setq beg (1+ stop)))
            (put-text-property beg end 'face 'my/hermes-terminal-output)))

(defun my/hermes-style-locations (beg end)
       (save-excursion
        (goto-char beg)
        (while (re-search-forward "^\\([^:\n]+\\):\\([0-9]+\\):" end t)
               (put-text-property (match-beginning 1) (match-end 1) 'face 'compilation-info)
               (put-text-property (match-beginning 2) (match-end 2) 'face 'line-number))))

(defun my/hermes-insert-detail (original entry &rest args)
       (let ((beg (point)))
            (prog1 (apply original entry args)
                   (pcase (plist-get entry :role)
                          ('tool (save-match-data (my/hermes-style-output beg (point))))
                          ('commentary
                           (add-text-properties beg (point)
                                                '(face my/hermes-terminal-output
                                                  line-prefix "      " wrap-prefix "      ")))))))

(defun my/hermes-fold-detail ()
       "Toggle the innermost disclosure and return to its header."
       (when-let* ((node (hermes-chat--entry-node-at (point)))
                   (entry (ewoc-data node))
                   ((hermes-chat--entry-expanded-p entry)))
                  (let* ((start (ewoc-location node))
                         (output (text-property-any start (line-end-position)
                                                    'action #'my/hermes-toggle-output)))
                        (if output
                            (progn (button-activate (button-at output)) (goto-char output))
                          (goto-char start)
                          (hermes-chat--toggle-entry-expanded (plist-get entry :id))))))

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
             (cond ((and transcript (memq (get-text-property (point) 'invisible)
                                          '(hermes-reasoning hermes-tools)))
                    (my/hermes-fold-detail))
                   (toggle (save-excursion (button-activate (button-at toggle))))
                   ((and transcript (my/hermes-tool-header-p))
                    (message "No expandable tool output on this row"))
                   (t (hermes-chat-tab)))))

(with-eval-after-load 'hermes-chat
        (advice-add 'hermes-chat--toggle-entry-expanded :before #'my/hermes-reset-output)
        (advice-add 'hermes-chat--render-history :around #'my/hermes-with-history-calls)
        (advice-add 'hermes-chat--repaint-history :around #'my/hermes-with-history-calls)
        (advice-add 'hermes-chat--insert-transient-toggle :filter-args #'my/hermes-terminal-toggle)
        (advice-add 'hermes-chat--insert-detail-body :around #'my/hermes-insert-detail)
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