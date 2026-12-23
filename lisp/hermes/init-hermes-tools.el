;;; init-hermes-tools.el --- Hermes tools -*- lexical-binding: t; -*-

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
             (setq entry (plist-put entry :my-name name))
             (setq entry (plist-put entry :my-args data))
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

(defun my/hermes-diagnostics (data &optional omit-status)
       (let ((code (hermes-transport--get data 'exit_code)))
            (append (cl-loop for key in '(stderr error warning _warning lint)
                             collect (my/hermes-diagnostic key (hermes-transport--get data key)))
                    (list (unless (or omit-status (member code '(nil 0 "0" :null :json-null)))
                                  (format "Exit code: %s" code))
                          (when (eq (hermes-transport--get data 'truncated) t)
                                "[Output truncated]")))))

(defun my/hermes-result-text (result &optional omit-empty)
       "Unwrap one Hermes envelope, never JSON printed by the command itself."
       (let* ((data (my/hermes-decode-result result))
              (parts (delq nil (cl-list* (my/hermes-result-body data)
                                         (my/hermes-write-summary data)
                                         (my/hermes-diagnostics data))))
              (lines (or parts (list (my/hermes-value-text data))))
              (text (mapconcat (lambda (s) (string-remove-suffix "\n" s))
                               (delete "" lines) "\n")))
             (if (string-empty-p text) (unless omit-empty "(No output)") text)))

(defface my/hermes-terminal-output
         '((t (:inherit (markdown-code-face fixed-pitch default) :extend t)))
         "Plain terminal output, styled like an unlabelled Markdown block.")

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

(defun my/hermes-skill-title (args)
       (let* ((data (my/hermes-parse-args args))
              (name (hermes-transport--non-blank-string (hermes-transport--get data 'name)))
              (file (hermes-transport--non-blank-string (hermes-transport--get data 'file_path)))
              (title (cond ((and name file) (format "📖 %s › %s" name (file-name-nondirectory file)))
                           (name (format "📖 skill_view · %s" name))
                           (t "📖 skill_view"))))
             (hermes-chat--first-line (hermes-chat--sanitize-content title))))

(defun my/hermes-skill-body (result)
       "Unwrap the displayed document without interpreting its Markdown as tool data."
       (let* ((data (my/hermes-decode-result result))
              (body (hermes-transport--get data 'content))
              (text (cond ((stringp body) body)
                          ((stringp data) data)
                          (t (my/hermes-result-text data)))))
             (hermes-chat--sanitize-content text)))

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

;; File views operate only on the captured output, never on the current file.
(defun my/hermes-tool-path (tool)
       (hermes-transport--non-blank-string
        (hermes-transport--get (plist-get tool :args) 'path)))

(defvar my/hermes-file-button-map
        (let ((map (make-sparse-keymap)))
             (set-keymap-parent map button-map)
             (define-key map (kbd "RET") #'my/hermes-return)
             (define-key map (kbd "<return>") #'my/hermes-return)
             map))

(defun my/hermes-location (beg end path line)
       (when (and path (integerp line) (> line 0))
             (add-text-properties beg end
                                  (list 'my/hermes-path path 'my/hermes-line line
                                        'mouse-face 'highlight 'help-echo "RET: visit current file"))))

(defun my/hermes-read-range (text)
       (when (string-match "\\`\\([0-9]+\\)|" text)
             (let* ((start (string-to-number (match-string 1 text)))
                    (last (+ start (cl-count ?\n (string-remove-suffix "\n" text)))))
                   (if (= start last) (format ":%d" start) (format ":%d–%d" start last)))))

(defun my/hermes-source-mode (path)
       ;; Do not pass arbitrary file names to `normal-mode' or run file locals.
       (pcase (file-name-extension path)
              ("el" 'emacs-lisp-mode) ("py" 'python-mode) ("rs" 'rust-mode)
              ("c" 'c-mode) ((or "h" "cpp" "cc" "hpp" "cxx") 'c++-mode)
              ((or "sh" "bash") 'sh-mode) ("js" 'js-mode) ("java" 'java-mode)))

(defun my/hermes-fontify-source (text mode)
       (with-temp-buffer
        (insert text)
        (when (and mode (fboundp mode))
              (dolist (span (hermes-chat--code-faces mode (point-min) (point-max)))
                      (put-text-property (1+ (nth 0 span)) (1+ (nth 1 span)) 'face (nth 2 span))))
        (buffer-string)))

(defun my/hermes-insert-numbered (text path)
       (let* ((rows (split-string (string-remove-suffix "\n" text) "\n"))
              (plain (replace-regexp-in-string "^[0-9]+|" "" (string-remove-suffix "\n" text)))
              (code (my/hermes-fontify-source plain (my/hermes-source-mode path))))
             (cl-mapc (lambda (row source)
                        (let ((beg (point)))
                             (when (string-match "\\`\\([0-9]+\\)|" row)
                                   (insert (propertize (match-string 0 row) 'face 'line-number)))
                             (insert source "\n")
                             (my/hermes-location beg (1- (point)) path (string-to-number row))))
                      rows (split-string code "\n"))))

(defun my/hermes-insert-diagnostics (data)
       (dolist (line (delq nil (my/hermes-diagnostics data)))
               (insert (propertize (hermes-chat--sanitize-content line) 'face 'warning) "\n")))

(defun my/hermes-render-read (tool)
       (when-let* ((path (my/hermes-tool-path tool))
                   (data (plist-get tool :data))
                   (body (hermes-transport--non-blank-string (hermes-transport--get data 'content)))
                   (text (hermes-chat--sanitize-content body))
                   (range (my/hermes-read-range text)))
                  (list :title (concat "📄 " path range) :path path :line (string-to-number text)
                        :insert (lambda () (my/hermes-insert-numbered text path)
                                          (my/hermes-insert-diagnostics data)))))

(defun my/hermes-render-write (tool)
       "Display only the receipt and any content explicitly returned by the tool."
       (let* ((data (plist-get tool :data))
              (bytes (hermes-transport--get data 'bytes_written))
              (path (or (my/hermes-tool-path tool) (hermes-transport--get data 'path))))
             (when (and (stringp path) (numberp bytes))
                   (list :title (format "📝 %s (%d bytes)" path bytes) :path path :line 1
                         :insert (lambda () (my/hermes-insert-result tool))))))

(defun my/hermes-insert-result (tool)
       (let ((beg (point)))
            (insert (hermes-chat--sanitize-content (my/hermes-result-text (plist-get tool :result))) "\n")
            (save-match-data (my/hermes-style-locations beg (point)))))

(defun my/hermes-render-search (tool)
       (when-let* ((pattern (hermes-transport--non-blank-string
                             (hermes-transport--get (plist-get tool :args) 'pattern)))
                   (data (plist-get tool :data))
                   (hits (hermes-transport--get data 'matches))
                   ((or (vectorp hits) (consp hits))))
                  (let ((n (length hits)))
                       (list :title (format "🔍 %s (%d %s)" pattern n (if (= n 1) "match" "matches"))
                             :insert (lambda () (my/hermes-insert-result tool))))))

(defun my/hermes-hunk-size (line)
       "Return the combined old and new line counts for a unified hunk."
       (if (string-match (rx bos "@@ -" (+ digit) (? "," (group (+ digit)))
                             " +" (+ digit) (? "," (group (+ digit))) " @@") line)
           (+ (string-to-number (or (match-string 1 line) "1"))
              (string-to-number (or (match-string 2 line) "1")))
         0))

(defun my/hermes-diff-face (line in-hunk)
       (cond ((and (not in-hunk) (string-match-p (rx bos (or "--- " "+++ " "diff --git ")) line))
              'diff-file-header)
             ((string-prefix-p "@@" line) 'diff-hunk-header)
             ((string-prefix-p "+" line) 'diff-added)
             ((string-prefix-p "-" line) 'diff-removed)))

(defun my/hermes-diff-faces (rows)
       (let ((remaining 0))
            (mapcar (lambda (line)
                      (let ((face (my/hermes-diff-face line (> remaining 0))))
                           (cond ((eq face 'diff-hunk-header) (setq remaining (my/hermes-hunk-size line)))
                                 ((memq face '(diff-added diff-removed)) (cl-decf remaining))
                                 ((string-prefix-p " " line) (cl-decf remaining 2))
                                 ((string-prefix-p "diff --git " line) (setq remaining 0)))
                           face))
                    rows)))

(defun my/hermes-insert-diff (rows faces data)
       (require 'diff-mode)
       (cl-mapc (lambda (line face) (insert (propertize line 'face face) "\n")) rows faces)
       (my/hermes-insert-diagnostics data))

(defun my/hermes-render-patch (tool)
       (when-let* ((data (plist-get tool :data))
                   (diff (hermes-transport--non-blank-string (hermes-transport--get data 'diff))))
                  (let* ((path (my/hermes-tool-path tool))
                         (rows (split-string (string-remove-suffix "\n" (hermes-chat--sanitize-content diff)) "\n"))
                         (faces (my/hermes-diff-faces rows)))
                        (list :title (format "📝 %s +%d −%d" (or path "patch")
                                             (cl-count 'diff-added faces) (cl-count 'diff-removed faces))
                              :path path :line 1 :insert (lambda () (my/hermes-insert-diff rows faces data))))))

(defun my/hermes-style-locations (beg end)
       (save-excursion
        (goto-char beg)
        (while (re-search-forward "^\\([^:\n]+\\):\\([0-9]+\\):" end t)
               (put-text-property (match-beginning 1) (match-end 1) 'face 'compilation-info)
               (put-text-property (match-beginning 2) (match-end 2) 'face 'line-number)
               (my/hermes-location (match-beginning 0) (line-end-position)
                                   (match-string-no-properties 1) (string-to-number (match-string 2))))))


;; Each renderer returns a title and a lazy inserter.  Nil delegates to the
;; generic renderer.  Never run source or fetch file contents while rendering.
(defvar my/hermes-tool-renderers
        '(("terminal" . my/hermes-render-command)
          ("execute_code" . my/hermes-render-command)
          ("skill_view" . my/hermes-render-skill)
          ("read_file" . my/hermes-render-read)
          ("search_files" . my/hermes-render-search)
          ("write_file" . my/hermes-render-write)
          ("patch" . my/hermes-render-patch)))

(defun my/hermes-failure (data)
       (let ((code (hermes-transport--get data 'exit_code)))
            (cond ((and (or (integerp code) (and (stringp code) (string-match-p "\\`-?[0-9]+\\'" code)))
                        (not (member code '(0 "0")))) (format "exit %s" code))
                  ((or (memq (hermes-transport--get data 'success) '(:false :json-false))
                       (my/hermes-diagnostic 'error (hermes-transport--get data 'error))) "failed"))))

(defun my/hermes-command-output (tool)
       "Exit status alone belongs on the header, not in an empty fold."
       (let* ((data (plist-get tool :data))
              (body (my/hermes-result-body data))
              (status-only (and (hermes-transport--field-present-p data 'exit_code)
                                (or (null body) (equal body ""))
                                (not (seq-some #'identity (my/hermes-diagnostics data t))))))
             (unless status-only (my/hermes-result-text (plist-get tool :result) t))))

(defun my/hermes-insert-command (source tool)
       (let* ((beg (point))
              (text (and (plist-get tool :result) (my/hermes-command-output tool)))
              (output (and text (hermes-chat--sanitize-content text))))
             (insert (my/hermes-source-body source output (plist-get tool :id)) "\n")
             (my/hermes-style-terminal beg (point))))

(defun my/hermes-render-command (tool)
       (when-let* ((source (my/hermes-source (plist-get tool :name) (plist-get tool :args)))
                   (title (my/hermes-source-summary source)))
                  (list :title title :open (get-text-property 0 'my/hermes-label title)
                        :insert (lambda () (my/hermes-insert-command source tool)))))

(defun my/hermes-render-skill (tool)
       (when-let* ((result (plist-get tool :result)))
                  (list :title (my/hermes-skill-title (plist-get tool :args))
                        :insert (lambda () (hermes-chat--insert-markdown (my/hermes-skill-body result))
                                           (insert "\n")))))

(defun my/hermes-render-generic (tool)
       (when-let* ((result (plist-get tool :result))
                   (content (plist-get tool :content))
                   (title (hermes-chat--first-line content)))
                  (list :title title :insert
                        (lambda ()
                          (unless (equal title content) (insert content "\n"))
                          (insert (hermes-chat--sanitize-content (my/hermes-result-text result)) "\n")))))

(defun my/hermes-tool-data (entry event)
       (let ((result (or (hermes-transport--non-blank-string (plist-get event :result-text))
                         (plist-get event :result) (plist-get entry :my-result))))
            (list :id (plist-get entry :id) :content (plist-get entry :content)
                  :name (or (plist-get entry :my-name) (hermes-chat--tool-name event))
                  :args (or (plist-get entry :my-args) (my/hermes-parse-args (plist-get event :args)))
                  :data (my/hermes-decode-result result)
                  :result (unless (equal result "") result))))

(defun my/hermes-tool-view (tool)
       (let* ((renderer (cdr (assoc (plist-get tool :name) my/hermes-tool-renderers)))
              (view (or (and renderer (funcall renderer tool)) (my/hermes-render-generic tool))))
             (when view
                   (plist-put view :failure (my/hermes-failure
                                            (plist-get tool :data))))))

(defun my/hermes-insert-tool-view (entry view)
       (let* ((open (hermes-chat--entry-expanded-p entry))
              (start (point))
              (raw (or (and open (plist-get view :open)) (plist-get view :title)))
              (title (hermes-chat--first-line (hermes-chat--sanitize-content raw)))
              (failure (plist-get view :failure))
              (marker (if failure '("✗" . error) (hermes-chat--entry-marker (plist-get entry :status))))
              (face (if failure 'error (hermes-chat--entry-head-face (plist-get entry :status)))))
             (insert (propertize (format "  %s " (car marker)) 'face (cdr marker)))
             (hermes-chat--insert-transient-toggle
              entry (if failure (concat title " · " failure) title) open (if (eq face 'shadow) 'default face))
             (when (plist-get view :path)
                   (my/hermes-location start (point) (plist-get view :path) (plist-get view :line))
                   (put-text-property start (point) 'keymap my/hermes-file-button-map))
             (insert "\n")
             (when open (hermes-chat--insert-detail-body entry (plist-get view :insert)))))

(defun my/hermes-insert-transient (original entry)
       "Keep native cards, recovery actions, prompt requests and diff links."
       (let* ((event (plist-get (plist-get entry :metadata) :event))
              (view (and (eq (plist-get entry :role) 'tool) (not (plist-get entry :card))
                         (not (plist-get (plist-get entry :metadata) :recovery-owner))
                         (not (plist-get event :prompt-request-p))
                         (not (hermes-chat--diff-blocks (or (plist-get entry :content) "")))
                         (my/hermes-tool-view (my/hermes-tool-data entry event)))))
             (if view (my/hermes-insert-tool-view entry view) (funcall original entry))))

(provide 'init-hermes-tools)
