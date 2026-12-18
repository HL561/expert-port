---
name: pdf
description: 用 Python 读取、创建和审阅 PDF 文件。当用户想读 PDF、生成新 PDF、填写 PDF 表单、合并/拆分 PDF，或做任何 PDF 相关任务时使用。
metadata: {}
---

# PDF 技能

当用户想读取、创建、编辑、合并、拆分或查看 PDF 文件时使用本技能。常见触发说法："PDF"、"读这个 PDF"、"生成 PDF"、"合并 PDF"、"拆分 PDF"、"填写 PDF 表单"、"从 PDF 提取文字"。

## 依赖

`reportlab` 和 `pypdf` 一般是可用的。`pdfplumber` 可能装了也可能没装 —— 运行时检查一下，没有就优雅降级：

```python
try:
    import pdfplumber
    HAS_PDFPLUMBER = True
except ImportError:
    HAS_PDFPLUMBER = False
```

## 读取 PDF

### 首选：渲染成 PNG 再视觉查看

把 PDF 每页转成 PNG 图片，再当图片读。这是最可靠的方法，能捕捉到文字提取会漏掉的图表、表格、示意图和版面。

```python
from PIL import Image
import pypdf, io

def pdf_pages_to_pil(pdf_path):
    """用 pypdf + Pillow 把 PDF 每页渲染成 PIL 图片。"""
    images = []
    reader = pypdf.PdfReader(pdf_path)
    for page in reader.pages:
        for img_obj in page.images:
            images.append(Image.open(io.BytesIO(img_obj.data)))
    return images
```

> 如果 PDF 里是矢量图或复杂版面、没有嵌入位图，就退回到文字提取（见下），并告知用户：完整的视觉渲染需要 poppler（Linux 用 `apt install poppler-utils`，macOS 用 `brew install poppler`）。

### 文字提取（兜底方案）

优先用 `pdfplumber`，没有就退回 `pypdf`：

```python
def extract_text(pdf_path):
    if HAS_PDFPLUMBER:
        import pdfplumber
        with pdfplumber.open(pdf_path) as pdf:
            return "\n".join(p.extract_text() or "" for p in pdf.pages)
    else:
        import pypdf
        reader = pypdf.PdfReader(pdf_path)
        return "\n".join(p.extract_text() or "" for p in reader.pages)
```

`pdfplumber` 的表格和版面提取更好；`pypdf` 是稳妥的基础方案。只要 PDF 里含图表或示意图，就绝不能只靠文字提取 —— 一定把这一局限告诉用户。

### 安装 pdfplumber（可选增强）

```
pip install "pdfplumber>=0.11.0"
```

## 创建 PDF

生成新 PDF 以 `reportlab` 为主。

### 基础文档

```python
from reportlab.lib.pagesizes import A4
from reportlab.platypus import SimpleDocTemplate, Paragraph, Spacer
from reportlab.lib.styles import getSampleStyleSheet
from reportlab.lib.units import cm

def create_pdf(output_path, title, body_text):
    doc = SimpleDocTemplate(output_path, pagesize=A4,
                            leftMargin=2.5*cm, rightMargin=2.5*cm,
                            topMargin=2.5*cm, bottomMargin=2.5*cm)
    styles = getSampleStyleSheet()
    story = [
        Paragraph(title, styles["Title"]),
        Spacer(1, 0.5*cm),
        Paragraph(body_text, styles["BodyText"]),
    ]
    doc.build(story)
```

### 每次有实质修改后都要渲染出来检查

每添加内容、改版面或调样式之后，把页面渲染成图片检查一遍再继续：

```python
from PIL import Image
import pypdf, io

def render_pdf_pages(pdf_path):
    """返回 PIL 图片列表，每页一张（仅限嵌入的位图）。"""
    reader = pypdf.PdfReader(pdf_path)
    images = []
    for i, page in enumerate(reader.pages):
        page_images = list(page.images)
        if page_images:
            images.append(Image.open(io.BytesIO(page_images[0].data)))
        else:
            print(f"第 {i+1} 页：没找到嵌入位图，请手动检查。")
    return images
```

打开查看返回的每张图。只要有不对劲的地方 —— 文字被裁切、元素重叠、表格错位 —— 先修好源文件再重新渲染，然后才继续。

## 合并与拆分 PDF

```python
import pypdf

def merge_pdfs(input_paths, output_path):
    writer = pypdf.PdfWriter()
    for path in input_paths:
        reader = pypdf.PdfReader(path)
        for page in reader.pages:
            writer.add_page(page)
    with open(output_path, "wb") as f:
        writer.write(f)

def split_pdf(input_path, output_dir):
    reader = pypdf.PdfReader(input_path)
    for i, page in enumerate(reader.pages):
        writer = pypdf.PdfWriter()
        writer.add_page(page)
        out = f"{output_dir}/page_{i+1}.pdf"
        with open(out, "wb") as f:
            writer.write(f)
        print(f"已保存：{out}")
```

## 质量要求

- 各页的字体、间距、页边距、配色保持一致。
- 不允许文字被裁切、元素重叠、黑块或表格破损。
- 图表、表格、图片必须清晰、对齐、标注齐全。
- 只用普通连字符（ASCII `-`），不要用 U+2011 不换行连字符或其他 Unicode 破折号。
- 最终文档里不能出现占位文字、工具内部 token 或格式错误的 URL。

## 交付前最终检查

没经过视觉检查、确认零格式问题之前，不要交付 PDF。逐页核对页码、页眉页脚、章节衔接。发现错别字、间距或对齐问题都要修掉，再重新渲染做最后一遍检查。
