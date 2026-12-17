"""Step Functions Task Dispatcher / Ingestion Lambda Handler."""

import sys
import types
from pathlib import Path

# Support `from src.*` imports when packaged from `src/` into Lambda `/var/task` root.
_TASK_ROOT = Path(__file__).resolve().parent.parent
if "src" not in sys.modules and not (_TASK_ROOT / "src").exists():
    _src_pkg = types.ModuleType("src")
    _src_pkg.__path__ = [str(_TASK_ROOT)]
    sys.modules["src"] = _src_pkg

import json
from typing import Any, Dict, Optional
import boto3

from src.ingestion.chunker import chunker
from src.ingestion.embedder import embedder
from src.ingestion.extractor import document_extractor
from src.ingestion.pii_redactor import pii_redactor
from src.ingestion.vector_store import vector_store
from src.shared.config import settings
from src.shared.logger import get_logger
from src.shared.models import DocumentChunk

logger = get_logger(__name__)

_s3_client = None


def _get_s3():
    global _s3_client
    if _s3_client is None:
        _s3_client = boto3.client("s3", region_name=settings.AWS_REGION)
    return _s3_client


def _save_artifact(bucket: str, key: str, payload: Any) -> str:
    """Writes intermediate Step Functions payload to S3 (claim-check pattern)."""
    _get_s3().put_object(
        Bucket=bucket,
        Key=key,
        Body=json.dumps(payload).encode("utf-8"),
        ContentType="application/json",
    )
    return key


def _load_artifact(bucket: str, key: str) -> Any:
    """Loads intermediate Step Functions payload from S3."""
    resp = _get_s3().get_object(Bucket=bucket, Key=key)
    return json.loads(resp["Body"].read().decode("utf-8"))


def lambda_handler(event: Dict[str, Any], context: Any) -> Dict[str, Any]:
    """Dispatches execution for each Step Functions ingestion pipeline step."""
    action = event.get("action")
    artifact_bucket: Optional[str] = event.get("artifact_bucket")
    execution_id: str = event.get("execution_id") or event.get("document_id") or "default"
    logger.info(f"Received ingestion event: {json.dumps({'action': action, 'execution_id': execution_id})}")

    try:
        # Step 1: Extract Document from S3
        if action == "extract":
            bucket = event["bucket"]
            key = event["key"]
            doc_id, raw_text, metadata = document_extractor.extract_from_s3(bucket, key)
            meta_dict = metadata.model_dump(mode="json")

            if artifact_bucket:
                artifact_key = f"tmp/{execution_id}/01_extracted.json"
                _save_artifact(artifact_bucket, artifact_key, {"raw_text": raw_text})
                return {
                    "document_id": doc_id,
                    "artifact_key": artifact_key,
                    "metadata": meta_dict,
                    "source_s3_uri": f"s3://{bucket}/{key}",
                }

            return {
                "document_id": doc_id,
                "raw_text": raw_text,
                "metadata": meta_dict,
                "source_s3_uri": f"s3://{bucket}/{key}",
            }

        # Step 2: Redact PII
        elif action == "redact_pii":
            text = (
                _load_artifact(artifact_bucket, event["artifact_key"])["raw_text"]
                if artifact_bucket and "artifact_key" in event
                else event["text"]
            )
            redacted_text, detected_entities = pii_redactor.redact_pii(text)

            if artifact_bucket:
                artifact_key = f"tmp/{execution_id}/02_redacted.json"
                _save_artifact(artifact_bucket, artifact_key, {"redacted_text": redacted_text})
                return {
                    "artifact_key": artifact_key,
                    "pii_entities_detected": detected_entities,
                }

            return {
                "redacted_text": redacted_text,
                "pii_entities_detected": detected_entities,
            }

        # Step 3: Semantic Chunking
        elif action == "chunk":
            document_id = event["document_id"]
            text = (
                _load_artifact(artifact_bucket, event["artifact_key"])["redacted_text"]
                if artifact_bucket and "artifact_key" in event
                else event["text"]
            )
            metadata = event.get("metadata", {})
            chunks = chunker.chunk_document(document_id, text, metadata)
            serialized_chunks = [c.model_dump(mode="json") for c in chunks]

            if artifact_bucket:
                artifact_key = f"tmp/{execution_id}/03_chunks.json"
                _save_artifact(artifact_bucket, artifact_key, {"chunks": serialized_chunks})
                return {
                    "artifact_key": artifact_key,
                    "total_chunks": len(chunks),
                }

            return {
                "chunks": serialized_chunks,
                "total_chunks": len(chunks),
            }

        # Step 4: Generate Bedrock Titan Embeddings v2
        elif action == "generate_embeddings":
            raw_chunks = (
                _load_artifact(artifact_bucket, event["artifact_key"])["chunks"]
                if artifact_bucket and "artifact_key" in event
                else event["chunks"]
            )
            chunks_obj = [DocumentChunk(**c) for c in raw_chunks]
            embedded_chunks = embedder.embed_chunks(chunks_obj)
            serialized_embedded = [c.model_dump(mode="json") for c in embedded_chunks]

            if artifact_bucket:
                artifact_key = f"tmp/{execution_id}/04_embedded.json"
                _save_artifact(artifact_bucket, artifact_key, {"embedded_chunks": serialized_embedded})
                return {
                    "artifact_key": artifact_key,
                    "model_id": embedder.model_id,
                }

            return {
                "embedded_chunks": serialized_embedded,
                "model_id": embedder.model_id,
            }

        # Step 5: Store Vectors in Aurora PostgreSQL pgvector
        elif action == "store_vectors":
            document_id = event["document_id"]
            source_s3_uri = event.get("source_s3_uri", "")
            raw_chunks = (
                _load_artifact(artifact_bucket, event["artifact_key"])["embedded_chunks"]
                if artifact_bucket and "artifact_key" in event
                else event["embedded_chunks"]
            )
            metadata = event.get("metadata", {})
            chunks_obj = [DocumentChunk(**c) for c in raw_chunks]
            stored_count = vector_store.store_document_and_chunks(
                document_id=document_id,
                source_uri=source_s3_uri,
                chunks=chunks_obj,
                metadata=metadata,
            )

            # Best-effort cleanup of intermediate S3 claim-check artifacts
            if artifact_bucket:
                for suffix in ("01_extracted.json", "02_redacted.json", "03_chunks.json", "04_embedded.json"):
                    try:
                        _get_s3().delete_object(Bucket=artifact_bucket, Key=f"tmp/{execution_id}/{suffix}")
                    except Exception:
                        pass

            return {
                "status": "COMPLETED",
                "chunks_indexed": stored_count,
                "document_id": document_id,
            }

        else:
            raise ValueError(f"Unknown action: {action}")

    except Exception as e:
        logger.error(f"Error executing action '{action}': {e}", exc_info=True)
        raise
